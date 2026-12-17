#!/bin/sh
# Install or upgrade relaydock-service.
#
# Short form (recommended):
#   curl -fsSL https://raw.githubusercontent.com/ShunziMe/SsScripts/main/relaydock/install-service.sh \
#     | sudo bash -s -- https://panel.example.com
# Optional 2nd arg = admin password (otherwise auto-generated):
#   ... | sudo bash -s -- https://panel.example.com 'MyStrongPass'
#
# Also accepts env: URL / PASS (or RELAYDOCK_PUBLIC_URL / RELAYDOCK_ADMIN_PASSWORD).
# MySQL: set RELAYDOCK_DB_DRIVER=mysql and RELAYDOCK_MYSQL_PASSWORD=...
set -eu

REPO="${RELAYDOCK_REPO:-ShunziMe/SsScripts}"
VERSION="${RELAYDOCK_VERSION:-v0.1.11}"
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
  : "${RELAYDOCK_DB_DRIVER:=sqlite}"
  export RELAYDOCK_PUBLIC_URL RELAYDOCK_ADMIN_PASSWORD RELAYDOCK_DB_DRIVER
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
    echo "RELAYDOCK_LISTEN=127.0.0.1:8080"
    echo "RELAYDOCK_DATA_DIR=${DATA_DIR}"
    echo "RELAYDOCK_PUBLIC_URL=${PUBLIC_URL}"
    echo "RELAYDOCK_SECURE_COOKIES=true"
    echo "RELAYDOCK_TRUST_PROXY=true"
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
    echo "管理命令: relaydock  （菜单 / 启停 / 更新 / 卸载）"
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
    curl -fsS http://127.0.0.1:8080/api/health >/dev/null && echo "Health check OK"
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
  echo "Docs: https://github.com/${REPO}/blob/main/docs/BT_PANEL_CN.md"
}

main "$@"
