#!/bin/sh
# Install or upgrade relaydock-service.
#
# Interactive (asks domain/IP, listen, DB, admin) — default for first install:
#   curl -fsSL https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock/install-service.sh | sudo bash
#
# Non-interactive:
#   curl -fsSL .../install-service.sh | sudo env RELAYDOCK_NONINTERACTIVE=1 bash -s -- https://panel.example.com
#   # or pre-set RELAYDOCK_PUBLIC_URL / RELAYDOCK_DB_DRIVER / ...
set -eu

REPO="${RELAYDOCK_REPO:-SsCat999/SsScripts}"
VERSION="${RELAYDOCK_VERSION:-v0.1.12}"
PREFIX="${RELAYDOCK_PREFIX:-/opt/relaydock}"
BIN_DIR="${PREFIX}/bin"
DATA_DIR="${PREFIX}/data"
BACKUP_DIR="${PREFIX}/backups"
RELEASES_DIR="${PREFIX}/releases"
ENV_DIR="${RELAYDOCK_ENV_DIR:-/etc/relaydock}"
ENV_FILE="${ENV_DIR}/service.env"
UNIT_FILE="/etc/systemd/system/relaydock.service"
SERVICE_USER="${RELAYDOCK_SERVICE_USER:-relaydock}"
BINARY_NAME="relaydock-service"
PACKAGE_BASE="${RELAYDOCK_PACKAGE_BASE:-https://raw.githubusercontent.com/${REPO}/main/packages/${VERSION}}"
GITHUB_TOKEN="${GITHUB_TOKEN:-${GH_TOKEN:-}}"

prompt() {
  # prompt "问题" "默认值" → sets REPLY; works under curl|bash via /dev/tty
  _p="$1"
  _d="${2:-}"
  if [ -n "${_d}" ]; then
    _msg="${_p} [${_d}]: "
  else
    _msg="${_p}: "
  fi
  if [ -r /dev/tty ]; then
    printf "%s" "${_msg}" > /dev/tty
    IFS= read -r REPLY < /dev/tty || REPLY=""
  elif [ -t 0 ]; then
    printf "%s" "${_msg}"
    IFS= read -r REPLY || REPLY=""
  else
    REPLY=""
  fi
  if [ -z "${REPLY}" ]; then
    REPLY="${_d}"
  fi
}

can_prompt() {
  [ -r /dev/tty ] || [ -t 0 ]
}

# Short aliases + positional: bash -s -- <public_url> [admin_password]
parse_args() {
  if [ -n "${URL:-}" ] && [ -z "${RELAYDOCK_PUBLIC_URL:-}" ]; then
    RELAYDOCK_PUBLIC_URL="${URL}"
  fi
  if [ -n "${PASS:-}" ] && [ -z "${RELAYDOCK_ADMIN_PASSWORD:-}" ]; then
    RELAYDOCK_ADMIN_PASSWORD="${PASS}"
  fi
  if [ "$#" -ge 1 ] && [ -n "${1}" ]; then
    RELAYDOCK_PUBLIC_URL="${1}"
  fi
  if [ "$#" -ge 2 ]; then
    RELAYDOCK_ADMIN_PASSWORD="${2}"
  fi
  export RELAYDOCK_PUBLIC_URL RELAYDOCK_ADMIN_PASSWORD
}

configure_interactive() {
  # Only for first install; upgrades keep existing env.
  if [ -f "${ENV_FILE}" ]; then
    return 0
  fi
  if [ "${RELAYDOCK_NONINTERACTIVE:-0}" = "1" ]; then
    : "${RELAYDOCK_PUBLIC_URL:=https://panel.example.com}"
    : "${RELAYDOCK_DB_DRIVER:=sqlite}"
    : "${RELAYDOCK_LISTEN:=127.0.0.1:8080}"
    export RELAYDOCK_PUBLIC_URL RELAYDOCK_DB_DRIVER RELAYDOCK_LISTEN
    return 0
  fi
  if ! can_prompt; then
    echo "无法交互输入（无 /dev/tty）。请用参数/环境变量，或设置 RELAYDOCK_NONINTERACTIVE=1。" >&2
    echo "示例: sudo bash -s -- https://panel.example.com" >&2
    exit 1
  fi

  echo
  echo "======== RelayDock 面板安装配置 ========"

  if [ -z "${RELAYDOCK_PUBLIC_URL:-}" ]; then
    prompt "访问方式  1)域名  2)公网IP" "1"
    _mode="${REPLY}"
    prompt "是否使用 HTTPS  1)是  2)否" "1"
    _https="${REPLY}"
    case "${_https}" in
      2|n|N|no|NO) _scheme="http" ;;
      *) _scheme="https" ;;
    esac
    case "${_mode}" in
      2|ip|IP)
        prompt "公网 IP" ""
        _host="${REPLY}"
        ;;
      *)
        prompt "域名（不要带 http/https）" "panel.example.com"
        _host="${REPLY}"
        ;;
    esac
    # strip accidental scheme/path
    _host="$(printf '%s' "${_host}" | sed -e 's|^https\?://||' -e 's|/.*||')"
    RELAYDOCK_PUBLIC_URL="${_scheme}://${_host}"
  else
    echo "公网访问地址: ${RELAYDOCK_PUBLIC_URL}"
  fi

  if [ -z "${RELAYDOCK_LISTEN:-}" ]; then
    echo
    echo "本机监听（面板进程绑定地址）"
    echo "  1) 127.0.0.1:8080  — 推荐，前面用 Nginx/Caddy 反代"
    echo "  2) 0.0.0.0:自定义端口 — 直接对外（需自行放行防火墙）"
    prompt "请选择" "1"
    case "${REPLY}" in
      2)
        prompt "监听端口" "8080"
        RELAYDOCK_LISTEN="0.0.0.0:${REPLY}"
        ;;
      *)
        RELAYDOCK_LISTEN="127.0.0.1:8080"
        ;;
    esac
  fi

  if [ -z "${RELAYDOCK_DB_DRIVER:-}" ]; then
    echo
    echo "数据库"
    echo "  1) SQLite — 默认，单机够用"
    echo "  2) MySQL  — 生产/宝塔推荐（请先建好库）"
    prompt "请选择" "1"
    case "${REPLY}" in
      2|mysql|MYSQL)
        RELAYDOCK_DB_DRIVER="mysql"
        prompt "MySQL 主机" "${RELAYDOCK_MYSQL_HOST:-127.0.0.1}"
        RELAYDOCK_MYSQL_HOST="${REPLY}"
        prompt "MySQL 端口" "${RELAYDOCK_MYSQL_PORT:-3306}"
        RELAYDOCK_MYSQL_PORT="${REPLY}"
        prompt "MySQL 用户" "${RELAYDOCK_MYSQL_USER:-relaydock}"
        RELAYDOCK_MYSQL_USER="${REPLY}"
        prompt "MySQL 密码" "${RELAYDOCK_MYSQL_PASSWORD:-}"
        RELAYDOCK_MYSQL_PASSWORD="${REPLY}"
        prompt "MySQL 库名" "${RELAYDOCK_MYSQL_DATABASE:-relaydock}"
        RELAYDOCK_MYSQL_DATABASE="${REPLY}"
        if [ -z "${RELAYDOCK_MYSQL_PASSWORD}" ]; then
          echo "MySQL 密码不能为空。" >&2
          exit 1
        fi
        ;;
      *)
        RELAYDOCK_DB_DRIVER="sqlite"
        ;;
    esac
  fi

  if [ -z "${RELAYDOCK_ADMIN_USERNAME:-}" ]; then
    prompt "管理员用户名" "admin"
    RELAYDOCK_ADMIN_USERNAME="${REPLY}"
  fi
  if [ -z "${RELAYDOCK_ADMIN_PASSWORD:-}" ]; then
    prompt "管理员密码（回车=自动生成）" ""
    RELAYDOCK_ADMIN_PASSWORD="${REPLY}"
  fi

  echo "========================================"
  echo "PUBLIC_URL=${RELAYDOCK_PUBLIC_URL}"
  echo "LISTEN=${RELAYDOCK_LISTEN}"
  echo "DB=${RELAYDOCK_DB_DRIVER}"
  echo "ADMIN_USER=${RELAYDOCK_ADMIN_USERNAME}"
  echo "========================================"
  prompt "确认开始安装？(Y/n)" "Y"
  case "${REPLY}" in
    n|N|no|NO) echo "已取消"; exit 0 ;;
  esac

  export RELAYDOCK_PUBLIC_URL RELAYDOCK_LISTEN RELAYDOCK_DB_DRIVER
  export RELAYDOCK_MYSQL_HOST RELAYDOCK_MYSQL_PORT RELAYDOCK_MYSQL_USER
  export RELAYDOCK_MYSQL_PASSWORD RELAYDOCK_MYSQL_DATABASE
  export RELAYDOCK_ADMIN_USERNAME RELAYDOCK_ADMIN_PASSWORD
}

need_root() {
  if [ "$(id -u)" -ne 0 ]; then
    echo "Run this installer as root (sudo)." >&2
    exit 1
  fi
}

detect_arch() {
  case "$(uname -s)" in
    Linux) OS="linux" ;;
    *)
      echo "This installer only supports Linux servers." >&2
      exit 1
      ;;
  esac
  case "$(uname -m)" in
    x86_64|amd64) ARCH="amd64" ;;
    aarch64|arm64) ARCH="arm64" ;;
    *)
      echo "Unsupported CPU architecture: $(uname -m)" >&2
      exit 1
      ;;
  esac
}

download() {
  source_url="$1"
  target_file="$2"
  if command -v curl >/dev/null 2>&1; then
    if [ -n "${GITHUB_TOKEN}" ]; then
      curl -fsSL --retry 3 --connect-timeout 15 \
        -H "Authorization: Bearer ${GITHUB_TOKEN}" \
        -H "Accept: application/octet-stream" \
        "${source_url}" -o "${target_file}"
    else
      curl -fsSL --retry 3 --connect-timeout 15 "${source_url}" -o "${target_file}"
    fi
  elif command -v wget >/dev/null 2>&1; then
    if [ -n "${GITHUB_TOKEN}" ]; then
      wget -q --timeout=15 --tries=3 \
        --header="Authorization: Bearer ${GITHUB_TOKEN}" \
        --header="Accept: application/octet-stream" \
        -O "${target_file}" "${source_url}"
    else
      wget -q --timeout=15 --tries=3 -O "${target_file}" "${source_url}"
    fi
  else
    echo "Install curl or wget first." >&2
    return 1
  fi
}

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{ print $1 }'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{ print $1 }'
  else
    echo ""
  fi
}

random_hex() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 16
  elif [ -r /dev/urandom ]; then
    od -An -N16 -tx1 /dev/urandom | tr -d ' \n'
  else
    date +%s%N | tr -cd '0-9a-f'
  fi
}

ensure_user() {
  if ! id "${SERVICE_USER}" >/dev/null 2>&1; then
    useradd --system --home "${PREFIX}" --shell /usr/sbin/nologin "${SERVICE_USER}" \
      || useradd --system --home "${PREFIX}" --shell /sbin/nologin "${SERVICE_USER}"
  fi
}

ensure_dirs() {
  mkdir -p "${BIN_DIR}" "${DATA_DIR}" "${BACKUP_DIR}" "${RELEASES_DIR}" "${ENV_DIR}"
  chown -R "${SERVICE_USER}:${SERVICE_USER}" "${PREFIX}"
  chmod 0750 "${DATA_DIR}" "${BACKUP_DIR}"
  chmod 0755 "${BIN_DIR}" "${RELEASES_DIR}"
  chmod 0750 "${ENV_DIR}"
}

write_unit() {
  after_deps="network-online.target"
  if [ "${DB_DRIVER}" = "mysql" ]; then
    after_deps="network-online.target mysql.service mysqld.service mariadb.service"
  fi
  cat > "${UNIT_FILE}" <<EOF
[Unit]
Description=RelayDock Service
Documentation=https://github.com/${REPO}
After=${after_deps}
Wants=network-online.target
# Prevent crash loops from exhausting disk/CPU and locking out SSH.
StartLimitIntervalSec=300
StartLimitBurst=5

[Service]
Type=simple
User=${SERVICE_USER}
Group=${SERVICE_USER}
WorkingDirectory=${PREFIX}
EnvironmentFile=${ENV_FILE}
ExecStart=${BIN_DIR}/${BINARY_NAME}
Restart=on-failure
RestartSec=10s
TimeoutStopSec=15s
LimitNOFILE=65536
NoNewPrivileges=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOF
}

write_env_if_missing() {
  if [ -f "${ENV_FILE}" ]; then
    echo "Keeping existing ${ENV_FILE}"
    return 0
  fi

  PUBLIC_URL="${RELAYDOCK_PUBLIC_URL:-https://panel.example.com}"
  LISTEN="${RELAYDOCK_LISTEN:-127.0.0.1:8080}"
  DB_DRIVER="${RELAYDOCK_DB_DRIVER:-sqlite}"
  ADMIN_USER="${RELAYDOCK_ADMIN_USERNAME:-admin}"
  ADMIN_PASSWORD="${RELAYDOCK_ADMIN_PASSWORD:-}"
  ADMIN_PATH="${RELAYDOCK_ADMIN_PATH:-}"
  MYSQL_HOST="${RELAYDOCK_MYSQL_HOST:-127.0.0.1}"
  MYSQL_PORT="${RELAYDOCK_MYSQL_PORT:-3306}"
  MYSQL_USER="${RELAYDOCK_MYSQL_USER:-relaydock}"
  MYSQL_PASSWORD="${RELAYDOCK_MYSQL_PASSWORD:-}"
  MYSQL_DATABASE="${RELAYDOCK_MYSQL_DATABASE:-relaydock}"
  MYSQL_TLS="${RELAYDOCK_MYSQL_TLS:-}"

  case "${PUBLIC_URL}" in
    https://*) SECURE_COOKIES=true ;;
    *) SECURE_COOKIES=false ;;
  esac
  case "${LISTEN}" in
    127.0.0.1:*|localhost:*) TRUST_PROXY=true ;;
    *) TRUST_PROXY=false ;;
  esac

  if [ "${DB_DRIVER}" = "mysql" ] && [ -z "${MYSQL_PASSWORD}" ]; then
    echo "MySQL selected but RELAYDOCK_MYSQL_PASSWORD is empty." >&2
    echo "Create the database in 宝塔 first, then rerun with RELAYDOCK_MYSQL_PASSWORD set." >&2
    exit 1
  fi

  if [ -z "${ADMIN_PASSWORD}" ]; then
    ADMIN_PASSWORD="$(random_hex)"
    GENERATED_ADMIN_PASSWORD=1
  else
    GENERATED_ADMIN_PASSWORD=0
  fi

  umask 077
  {
    echo "RELAYDOCK_LISTEN=${LISTEN}"
    echo "RELAYDOCK_DATA_DIR=${DATA_DIR}"
    echo "RELAYDOCK_PUBLIC_URL=${PUBLIC_URL}"
    echo "RELAYDOCK_SECURE_COOKIES=${SECURE_COOKIES}"
    echo "RELAYDOCK_TRUST_PROXY=${TRUST_PROXY}"
    echo "RELAYDOCK_ADMIN_USERNAME=${ADMIN_USER}"
    echo "RELAYDOCK_ADMIN_PASSWORD=${ADMIN_PASSWORD}"
    echo "RELAYDOCK_ADMIN_PATH=${ADMIN_PATH}"
    echo "RELAYDOCK_DB_DRIVER=${DB_DRIVER}"
    if [ "${DB_DRIVER}" = "mysql" ]; then
      echo "RELAYDOCK_MYSQL_HOST=${MYSQL_HOST}"
      echo "RELAYDOCK_MYSQL_PORT=${MYSQL_PORT}"
      echo "RELAYDOCK_MYSQL_USER=${MYSQL_USER}"
      echo "RELAYDOCK_MYSQL_PASSWORD=${MYSQL_PASSWORD}"
      echo "RELAYDOCK_MYSQL_DATABASE=${MYSQL_DATABASE}"
      echo "RELAYDOCK_MYSQL_TLS=${MYSQL_TLS}"
    else
      echo "RELAYDOCK_DB_PATH=${DATA_DIR}/relaydock.db"
    fi
  } > "${ENV_FILE}"
  chmod 0600 "${ENV_FILE}"
  chown root:root "${ENV_FILE}"

  echo "Wrote ${ENV_FILE}"
  if [ "${GENERATED_ADMIN_PASSWORD}" = "1" ]; then
    echo "Generated admin password: ${ADMIN_PASSWORD}"
    echo "Save it now; it is also stored in ${ENV_FILE}."
  fi
}

install_binary() {
  ASSET="${BINARY_NAME}-${OS}-${ARCH}"
  DOWNLOAD_URL="${PACKAGE_BASE}/${ASSET}"

  TMP_FILE="$(mktemp "${TMPDIR:-/tmp}/relaydock-service.XXXXXX")"
  CHECKSUM_FILE="${TMP_FILE}.sha256"
  trap 'rm -f "${TMP_FILE}" "${CHECKSUM_FILE}"' EXIT INT TERM

  echo "Downloading ${DOWNLOAD_URL}"
  if ! download "${DOWNLOAD_URL}" "${TMP_FILE}"; then
    echo "Unable to download ${DOWNLOAD_URL}" >&2
    echo "Put ${ASSET} into ${REPO}/packages/${VERSION}/ and push, or set RELAYDOCK_PACKAGE_BASE." >&2
    exit 1
  fi

  if download "${DOWNLOAD_URL}.sha256" "${CHECKSUM_FILE}"; then
    EXPECTED_HASH="$(awk 'NR == 1 { print $1 }' "${CHECKSUM_FILE}")"
    ACTUAL_HASH="$(sha256_of "${TMP_FILE}")"
    if [ -n "${EXPECTED_HASH}" ] && [ -n "${ACTUAL_HASH}" ] &&
      [ "${EXPECTED_HASH}" != "${ACTUAL_HASH}" ]; then
      echo "Checksum verification failed for ${ASSET}" >&2
      exit 1
    fi
    echo "Checksum OK"
  else
    echo "Checksum file was not available; continuing without verification." >&2
  fi

  TARGET="${BIN_DIR}/${BINARY_NAME}"
  if [ -x "${TARGET}" ]; then
    stamp="$(date +%Y%m%d-%H%M%S)"
    cp -a "${TARGET}" "${RELEASES_DIR}/${BINARY_NAME}-${stamp}"
    echo "Backed up previous binary to ${RELEASES_DIR}/${BINARY_NAME}-${stamp}"
  fi

  install -m 0755 "${TMP_FILE}" "${TARGET}.next"
  mv "${TARGET}.next" "${TARGET}"
  chown root:root "${TARGET}"
  echo "Installed ${TARGET}"
}

print_nginx_hint() {
  cat <<'EOF'

Next: configure 宝塔 Nginx reverse proxy to 127.0.0.1:8080, enable HTTPS,
and open TCP 20000-60000 for user relays if needed.

Example 伪静态 / site config:

location / {
    proxy_pass http://127.0.0.1:8080;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header Connection "";
    proxy_read_timeout 300s;
    proxy_send_timeout 300s;
    client_max_body_size 4m;
}

location ~ ^/api/v1/(service-tunnel|agent/tunnel)$ {
    proxy_pass http://127.0.0.1:8080;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_read_timeout 3600s;
    proxy_send_timeout 3600s;
}

EOF
}

install_ctl() {
  ctl_src=""
  script_dir="$(CDPATH= cd -- "$(dirname "$0")" 2>/dev/null && pwd || true)"
  if [ -n "${script_dir}" ] && [ -f "${script_dir}/ctl.sh" ]; then
    ctl_src="${script_dir}/ctl.sh"
  elif [ -n "${script_dir}" ] && [ -f "${script_dir}/relaydock.sh" ]; then
    ctl_src="${script_dir}/relaydock.sh"
  fi
  if [ -n "${ctl_src}" ]; then
    install -m 0755 "${ctl_src}" /usr/local/bin/relaydock
  else
    tmp="$(mktemp)"
    if download "https://raw.githubusercontent.com/${REPO}/main/relaydock/relaydock.sh" "${tmp}" 2>/dev/null \
      || download "https://raw.githubusercontent.com/${REPO}/main/relaydock/ctl.sh" "${tmp}"; then
      install -m 0755 "${tmp}" /usr/local/bin/relaydock
    fi
    rm -f "${tmp}"
  fi
  if [ -x /usr/local/bin/relaydock ]; then
    ln -sfn /usr/local/bin/relaydock /usr/bin/relaydock
    if [ -d /etc/profile.d ]; then
      cat > /etc/profile.d/relaydock.sh <<'EOF'
# RelayDock management CLI
export PATH="/usr/local/bin:/usr/bin:${PATH}"
EOF
      chmod 0644 /etc/profile.d/relaydock.sh
    fi
    echo "管理命令: /usr/bin/relaydock"
    echo "当前终端如找不到命令，先执行: source /etc/profile.d/relaydock.sh; hash -r"
  fi
}

start_service() {
  if ! command -v systemctl >/dev/null 2>&1; then
    echo "systemd not found; binary and env are installed, start the service manually." >&2
    return 0
  fi
  systemctl daemon-reload
  systemctl enable relaydock >/dev/null
  if [ "${RELAYDOCK_SKIP_START:-0}" = "1" ]; then
    echo "Skipped start (RELAYDOCK_SKIP_START=1)."
    return 0
  fi
  systemctl restart relaydock
  sleep 1
  if systemctl is-active --quiet relaydock; then
    echo "Service is active."
  else
    echo "Service failed to start. Recent logs:" >&2
    journalctl -u relaydock -n 40 --no-pager >&2 || true
    exit 1
  fi
  if command -v curl >/dev/null 2>&1; then
    health_url="http://127.0.0.1:8080/api/health"
    if [ -f "${ENV_FILE}" ]; then
      listen_val="$(awk -F= '/^RELAYDOCK_LISTEN=/{print $2; exit}' "${ENV_FILE}" || true)"
      case "${listen_val}" in
        *:*)
          health_host="$(printf '%s' "${listen_val}" | sed 's/0\.0\.0\.0/127.0.0.1/;s/\[::\]/127.0.0.1/')"
          health_url="http://${health_host}/api/health"
          ;;
      esac
    fi
    curl -fsS "${health_url}" >/dev/null && echo "Health check OK"
  fi
  echo
  echo "Check bootstrap admin path / password in logs if needed:"
  echo "  journalctl -u relaydock -n 80 --no-pager"
  echo "日常管理: sudo relaydock"
}

# DB_DRIVER is also needed by write_unit when env already exists.
load_db_driver() {
  if [ -n "${RELAYDOCK_DB_DRIVER:-}" ]; then
    DB_DRIVER="${RELAYDOCK_DB_DRIVER}"
    return 0
  fi
  if [ -f "${ENV_FILE}" ]; then
    DB_DRIVER="$(awk -F= '/^RELAYDOCK_DB_DRIVER=/{print $2; exit}' "${ENV_FILE}")"
  fi
  DB_DRIVER="${DB_DRIVER:-sqlite}"
}

main() {
  parse_args "$@"
  need_root
  configure_interactive
  detect_arch
  ensure_user
  ensure_dirs
  load_db_driver
  write_env_if_missing
  # Refresh DB_DRIVER after possible first-time write.
  load_db_driver
  write_unit
  install_binary
  install_ctl
  start_service
  print_nginx_hint
  echo "Done. Portal: ${RELAYDOCK_PUBLIC_URL:-see RELAYDOCK_PUBLIC_URL in ${ENV_FILE}}"
  echo "Docs: https://github.com/ShunziMe/relaydock/blob/main/docs/BT_PANEL_CN.md"
}

main "$@"
