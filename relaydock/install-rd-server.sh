#!/bin/sh
# Install or upgrade rd-server from GitHub Releases.
# Public repo:
#   curl -fsSL https://raw.githubusercontent.com/ShunziMe/relaydock/main/scripts/install-rd-server.sh | sudo bash
# Private repo (needs a PAT with repo/contents+release read):
#   curl -fsSL -H "Authorization: Bearer $GITHUB_TOKEN" \
#     -H "Accept: application/vnd.github.v3.raw" \
#     "https://api.github.com/repos/ShunziMe/relaydock/contents/scripts/install-rd-server.sh?ref=main" \
#     | sudo env GITHUB_TOKEN="$GITHUB_TOKEN" bash
# Optional environment:
#   GITHUB_TOKEN / GH_TOKEN   required for private repos
#   RELAYDOCK_REPO=ShunziMe/relaydock
#   RELAYDOCK_VERSION=latest|v0.1.0
#   RELAYDOCK_PUBLIC_URL=https://panel.example.com
#   RELAYDOCK_DB_DRIVER=sqlite|mysql
#   RELAYDOCK_MYSQL_HOST=127.0.0.1
#   RELAYDOCK_MYSQL_PORT=3306
#   RELAYDOCK_MYSQL_USER=relaydock
#   RELAYDOCK_MYSQL_PASSWORD=...
#   RELAYDOCK_MYSQL_DATABASE=relaydock
#   RELAYDOCK_ADMIN_USERNAME=admin
#   RELAYDOCK_ADMIN_PASSWORD=...
#   RELAYDOCK_ADMIN_PATH=
#   RELAYDOCK_SKIP_START=1
set -eu

REPO="${RELAYDOCK_REPO:-ShunziMe/relaydock}"
VERSION="${RELAYDOCK_VERSION:-latest}"
PREFIX="${RELAYDOCK_PREFIX:-/opt/relaydock}"
BIN_DIR="${PREFIX}/bin"
DATA_DIR="${PREFIX}/data"
BACKUP_DIR="${PREFIX}/backups"
RELEASES_DIR="${PREFIX}/releases"
ENV_DIR="${RELAYDOCK_ENV_DIR:-/etc/relaydock}"
ENV_FILE="${ENV_DIR}/service.env"
UNIT_FILE="/etc/systemd/system/rd-server.service"
SERVICE_USER="${RELAYDOCK_SERVICE_USER:-relaydock}"
BINARY_NAME="rd-server"
GITHUB_TOKEN="${GITHUB_TOKEN:-${GH_TOKEN:-}}"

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

is_github_url() {
  case "$1" in
    *github.com/*|*githubusercontent.com/*) return 0 ;;
    *) return 1 ;;
  esac
}

append_proxy_candidate() {
  candidate="$1"
  [ -n "${candidate}" ] || return 0
  case " ${PROXY_CANDIDATES} " in
    *" ${candidate} "*) return 0 ;;
  esac
  PROXY_CANDIDATES="${PROXY_CANDIDATES} ${candidate}"
}


append_wsl_host_proxy() {
  host_ip="$1"
  [ -n "${host_ip}" ] || return 0
  case "${host_ip}" in
    127.*|::1) return 0 ;;
  esac
  append_proxy_candidate "socks5h://${host_ip}:1080"
  append_proxy_candidate "http://${host_ip}:1080"
  append_proxy_candidate "socks5h://${host_ip}:10808"
  append_proxy_candidate "http://${host_ip}:10808"
  append_proxy_candidate "http://${host_ip}:7890"
  append_proxy_candidate "http://${host_ip}:7897"
}

collect_download_proxies() {
  PROXY_CANDIDATES=""
  append_proxy_candidate "${RELAYDOCK_DOWNLOAD_PROXY:-}"
  append_proxy_candidate "${ALL_PROXY:-}"
  append_proxy_candidate "${all_proxy:-}"
  append_proxy_candidate "${HTTPS_PROXY:-}"
  append_proxy_candidate "${https_proxy:-}"
  append_proxy_candidate "${HTTP_PROXY:-}"
  append_proxy_candidate "${http_proxy:-}"
  append_proxy_candidate "socks5h://127.0.0.1:1080"
  append_proxy_candidate "http://127.0.0.1:1080"
  append_proxy_candidate "socks5h://127.0.0.1:10808"
  append_proxy_candidate "http://127.0.0.1:7890"
  append_proxy_candidate "http://127.0.0.1:7897"
  if grep -qiE 'microsoft|wsl' /proc/version 2>/dev/null; then
    # WSL2 NAT: Windows host is usually the default gateway.
    # resolv.conf nameserver is often a DNS stub such as 10.255.255.254.
    for host_ip in $(ip route 2>/dev/null | awk '/default/ { print $3; exit }' || true)       $(awk '/^nameserver / { print $2 }' /etc/resolv.conf 2>/dev/null || true); do
      append_wsl_host_proxy "${host_ip}"
    done
  fi
}

fetch_url() {
  source_url="$1"
  target_file="$2"
  proxy_url="$3"
  direct="$4"
  if command -v curl >/dev/null 2>&1; then
    if [ "${direct}" = "1" ]; then
      if [ -n "${GITHUB_TOKEN:-}" ]; then
        curl -fsSL --noproxy '*' --retry 2 --connect-timeout 8 \
          -H "Authorization: Bearer ${GITHUB_TOKEN}" \
          -H "Accept: application/octet-stream" \
          "${source_url}" -o "${target_file}"
      else
        curl -fsSL --noproxy '*' --retry 2 --connect-timeout 8 "${source_url}" -o "${target_file}"
      fi
    elif [ -n "${proxy_url}" ]; then
      if [ -n "${GITHUB_TOKEN:-}" ]; then
        curl -fsSL --proxy "${proxy_url}" --retry 2 --connect-timeout 6 \
          -H "Authorization: Bearer ${GITHUB_TOKEN}" \
          -H "Accept: application/octet-stream" \
          "${source_url}" -o "${target_file}"
      else
        curl -fsSL --proxy "${proxy_url}" --retry 2 --connect-timeout 6 "${source_url}" -o "${target_file}"
      fi
    elif [ -n "${GITHUB_TOKEN:-}" ]; then
      curl -fsSL --retry 3 --connect-timeout 15 \
        -H "Authorization: Bearer ${GITHUB_TOKEN}" \
        -H "Accept: application/octet-stream" \
        "${source_url}" -o "${target_file}"
    else
      curl -fsSL --retry 3 --connect-timeout 15 "${source_url}" -o "${target_file}"
    fi
  elif command -v wget >/dev/null 2>&1; then
    if [ "${direct}" = "1" ]; then
      if [ -n "${GITHUB_TOKEN:-}" ]; then
        wget -q --no-proxy --timeout=8 --tries=2 \
          --header="Authorization: Bearer ${GITHUB_TOKEN}" \
          --header="Accept: application/octet-stream" \
          -O "${target_file}" "${source_url}"
      else
        wget -q --no-proxy --timeout=8 --tries=2 -O "${target_file}" "${source_url}"
      fi
    elif [ -n "${proxy_url}" ]; then
      if [ -n "${GITHUB_TOKEN:-}" ]; then
        https_proxy="${proxy_url}" http_proxy="${proxy_url}" all_proxy="${proxy_url}" \
          wget -q --timeout=8 --tries=2 \
            --header="Authorization: Bearer ${GITHUB_TOKEN}" \
            --header="Accept: application/octet-stream" \
            -O "${target_file}" "${source_url}"
      else
        https_proxy="${proxy_url}" http_proxy="${proxy_url}" all_proxy="${proxy_url}" \
          wget -q --timeout=8 --tries=2 -O "${target_file}" "${source_url}"
      fi
    elif [ -n "${GITHUB_TOKEN:-}" ]; then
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

download() {
  source_url="$1"
  target_file="$2"
  if ! is_github_url "${source_url}"; then
    fetch_url "${source_url}" "${target_file}" "" ""
    return
  fi
  echo "Checking GitHub connectivity for ${source_url}"
  if fetch_url "${source_url}" "${target_file}" "" "1"; then
    echo "GitHub is reachable directly."
    return 0
  fi
  echo "GitHub is not reachable directly; looking for a proxy..."
  collect_download_proxies
  for proxy_url in ${PROXY_CANDIDATES}; do
    echo "Trying proxy ${proxy_url}"
    if fetch_url "${source_url}" "${target_file}" "${proxy_url}" ""; then
      echo "Downloaded through proxy ${proxy_url}"
      return 0
    fi
  done
  echo "无法直连 GitHub，也没有找到可用代理。" >&2
  echo "请开启 SOCKS5 或 HTTP 代理后重试，例如: export ALL_PROXY=socks5h://127.0.0.1:1080" >&2
  return 1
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

env_value() {
  file="$1"
  key="$2"
  if [ -f "${file}" ]; then
    awk -F= -v key="${key}" '$1 == key { print substr($0, index($0, "=") + 1); exit }' "${file}"
  fi
}

listen_port() {
  listen="$1"
  case "${listen}" in
    *:*) printf '%s\n' "${listen##*:}" ;;
    *) printf '%s\n' "${listen}" ;;
  esac
}

listen_host() {
  listen="$1"
  case "${listen}" in
    *:*) printf '%s\n' "${listen%:*}" ;;
    *) printf '%s\n' "127.0.0.1" ;;
  esac
}

port_is_number() {
  case "$1" in
    ""|*[!0-9]*) return 1 ;;
  esac
  [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

tcp_port_listening() {
  port="$1"
  port_is_number "${port}" || return 1
  if command -v ss >/dev/null 2>&1; then
    ss -lnt 2>/dev/null | awk -v port="${port}" '
      NR > 1 {
        addr = $4
        n = split(addr, parts, ":")
        if (parts[n] == port) found = 1
      }
      END { exit found ? 0 : 1 }
    ' && return 0
  fi
  if command -v netstat >/dev/null 2>&1; then
    netstat -lnt 2>/dev/null | awk -v port="${port}" '
      $1 ~ /^tcp/ {
        addr = $4
        n = split(addr, parts, ":")
        if (parts[n] == port) found = 1
      }
      END { exit found ? 0 : 1 }
    ' && return 0
  fi
  hex="$(printf '%04X' "${port}")"
  for table in /proc/net/tcp /proc/net/tcp6; do
    [ -r "${table}" ] || continue
    awk -v hex="${hex}" '
      NR > 1 && $4 == "0A" {
        split($2, parts, ":")
        if (toupper(parts[2]) == hex) found = 1
      }
      END { exit found ? 0 : 1 }
    ' "${table}" && return 0
  done
  return 1
}

describe_tcp_port_owner() {
  port="$1"
  if command -v ss >/dev/null 2>&1; then
    ss -lntp 2>/dev/null | awk -v port="${port}" '
      NR == 1 { print; next }
      {
        addr = $4
        n = split(addr, parts, ":")
        if (parts[n] == port) print
      }
    '
  fi
}

tcp_port_owned_by_panel() {
  port="$1"
  if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet rd-server; then
    return 0
  fi
  if command -v ss >/dev/null 2>&1; then
    pids="$(ss -lntp 2>/dev/null | awk -v port="${port}" '
      {
        addr = $4
        n = split(addr, parts, ":")
        if (parts[n] != port) next
        while (match($0, /pid=[0-9]+/)) {
          print substr($0, RSTART + 4, RLENGTH - 4)
          $0 = substr($0, RSTART + RLENGTH)
        }
      }
    ')"
    for pid in ${pids}; do
      exe="$(readlink "/proc/${pid}/exe" 2>/dev/null || true)"
      case "${exe}" in
        "${PREFIX}"/*) return 0 ;;
      esac
    done
  fi
  return 1
}

set_env_value() {
  key="$1"
  value="$2"
  [ -f "${ENV_FILE}" ] || return 0
  tmp="$(mktemp "${ENV_FILE}.tmp.XXXXXX")"
  awk -v key="${key}" -v value="${value}" '
    BEGIN { prefix = key "="; done = 0 }
    index($0, prefix) == 1 { print prefix value; done = 1; next }
    { print }
    END { if (!done) print prefix value }
  ' "${ENV_FILE}" > "${tmp}"
  mv "${tmp}" "${ENV_FILE}"
  chmod 0600 "${ENV_FILE}"
}

ensure_panel_listen() {
  listen="${1:-}"
  if [ -z "${listen}" ]; then
    listen="127.0.0.1:8080"
  fi
  while :; do
    port="$(listen_port "${listen}")"
    host="$(listen_host "${listen}")"
    if ! port_is_number "${port}"; then
      echo "Invalid listen address: ${listen}" >&2
      exit 1
    fi
    if ! tcp_port_listening "${port}"; then
      RELAYDOCK_LISTEN="${listen}"
      export RELAYDOCK_LISTEN
      return 0
    fi
    if tcp_port_owned_by_panel "${port}"; then
      echo "Listen port ${port} is already used by this panel; continuing."
      RELAYDOCK_LISTEN="${listen}"
      export RELAYDOCK_LISTEN
      return 0
    fi
    echo "Port ${port} is occupied; the panel cannot listen on ${listen}." >&2
    echo "Change the listen port and retry." >&2
    describe_tcp_port_owner "${port}" >&2 || true
    if [ -r /dev/tty ] && [ "${RELAYDOCK_NONINTERACTIVE:-0}" != "1" ]; then
      printf "New listen port: " > /dev/tty
      REPLY=""
      IFS= read -r REPLY < /dev/tty || REPLY=""
      if port_is_number "${REPLY}"; then
        listen="${host}:${REPLY}"
        continue
      fi
      echo "Port must be a number between 1 and 65535." >&2
      continue
    fi
    echo "Set RELAYDOCK_LISTEN=${host}:NEWPORT and rerun the installer." >&2
    exit 1
  done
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
Description=RelayDock rd-server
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
  chmod 0644 "${UNIT_FILE}"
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
  if [ "${VERSION}" = "latest" ]; then
    DOWNLOAD_URL="https://github.com/${REPO}/releases/latest/download/${ASSET}"
  else
    DOWNLOAD_URL="https://github.com/${REPO}/releases/download/${VERSION}/${ASSET}"
  fi

  TMP_FILE="$(mktemp "${TMPDIR:-/tmp}/rd-server.XXXXXX")"
  CHECKSUM_FILE="${TMP_FILE}.sha256"
  trap 'rm -f "${TMP_FILE}" "${CHECKSUM_FILE}"' EXIT INT TERM

  echo "Downloading ${DOWNLOAD_URL}"
  if ! download "${DOWNLOAD_URL}" "${TMP_FILE}"; then
    echo "Unable to download prebuilt binary from GitHub Releases." >&2
    echo "If the repository is private, export GITHUB_TOKEN (classic PAT with repo scope) and retry." >&2
    echo "Also confirm a release tag published ${ASSET}: https://github.com/${REPO}/releases" >&2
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

install_firewall_helper() {
  firewall_asset="rd-firewall-${OS}-${ARCH}"
  if [ "${VERSION}" = "latest" ]; then
    download_url="https://github.com/${REPO}/releases/latest/download/${firewall_asset}"
  else
    download_url="https://github.com/${REPO}/releases/download/${VERSION}/${firewall_asset}"
  fi
  firewall_tmp="$(mktemp "${TMPDIR:-/tmp}/rd-firewall.XXXXXX")"
  if ! download "${download_url}" "${firewall_tmp}"; then
    echo "未找到 ${firewall_asset}，自动放行端口将在下次完整更新后启用。"
    rm -f "${firewall_tmp}"
    return 0
  fi
  install -m 0755 "${firewall_tmp}" "${BIN_DIR}/rd-firewall"
  chown root:root "${BIN_DIR}/rd-firewall"
  rm -f "${firewall_tmp}"
  cat > /etc/systemd/system/rd-firewall-server.service <<EOF
[Unit]
Description=RelayDock server firewall sync
After=network-online.target

[Service]
Type=oneshot
ExecStart=${BIN_DIR}/rd-firewall sync --state ${DATA_DIR}/firewall-desired.json --applied ${DATA_DIR}/firewall-applied.json --status ${DATA_DIR}/firewall-status.json
EOF
  cat > /etc/systemd/system/rd-firewall-server.path <<EOF
[Unit]
Description=Watch RelayDock server firewall desired ports

[Path]
PathChanged=${DATA_DIR}/firewall-desired.json
PathModified=${DATA_DIR}/firewall-desired.json
Unit=rd-firewall-server.service

[Install]
WantedBy=multi-user.target
EOF
  if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload
    systemctl enable --now rd-firewall-server.path >/dev/null 2>&1 || true
    if [ -f "${DATA_DIR}/firewall-desired.json" ]; then
      systemctl start rd-firewall-server.service >/dev/null 2>&1 || true
    fi
  fi
  echo "Installed ${BIN_DIR}/rd-firewall"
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

start_service() {
  if ! command -v systemctl >/dev/null 2>&1; then
    echo "systemd not found; binary and env are installed, start the service manually." >&2
    return 0
  fi
  systemctl daemon-reload
  systemctl enable rd-server >/dev/null
  if [ "${RELAYDOCK_SKIP_START:-0}" = "1" ]; then
    echo "Skipped start (RELAYDOCK_SKIP_START=1)."
    return 0
  fi
  systemctl restart rd-server
  sleep 1
  if systemctl is-active --quiet rd-server; then
    echo "Service is active."
  else
    echo "Service failed to start. Recent logs:" >&2
    journalctl -u rd-server -n 40 --no-pager >&2 || true
    exit 1
  fi
  if command -v curl >/dev/null 2>&1; then
    health_url="http://127.0.0.1:8080/api/health"
    if [ -f "${ENV_FILE}" ]; then
      listen_val="$(env_value "${ENV_FILE}" RELAYDOCK_LISTEN)"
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
  echo "  journalctl -u rd-server -n 80 --no-pager"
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
  need_root
  detect_arch
  ensure_user
  ensure_dirs
  load_db_driver
  if [ -f "${ENV_FILE}" ]; then
    current_listen="$(env_value "${ENV_FILE}" RELAYDOCK_LISTEN)"
    ensure_panel_listen "${current_listen:-127.0.0.1:8080}"
    if [ -n "${current_listen}" ] && [ "${RELAYDOCK_LISTEN}" != "${current_listen}" ]; then
      set_env_value RELAYDOCK_LISTEN "${RELAYDOCK_LISTEN}"
      echo "Updated ${ENV_FILE} listen address to ${RELAYDOCK_LISTEN}"
    fi
  else
    ensure_panel_listen "${RELAYDOCK_LISTEN:-127.0.0.1:8080}"
  fi
  write_env_if_missing
  # Refresh DB_DRIVER after possible first-time write.
  load_db_driver
  write_unit
  install_binary
  install_firewall_helper
  ensure_panel_listen "$(env_value "${ENV_FILE}" RELAYDOCK_LISTEN)"
  start_service
  print_nginx_hint
  echo "Done. Portal: ${RELAYDOCK_PUBLIC_URL:-see RELAYDOCK_PUBLIC_URL in ${ENV_FILE}}"
  echo "Docs: https://github.com/${REPO}/blob/main/docs/BT_PANEL_CN.md"
}

main "$@"
