#!/bin/sh
# Install or upgrade rd-server (RelayDock panel).
#
# Interactive (asks domain/IP, listen, DB, admin) — default for first install:
#   curl -fsSL https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock/install-service.sh | sudo bash
#
# Non-interactive:
#   curl -fsSL .../install-service.sh | sudo env RELAYDOCK_NONINTERACTIVE=1 bash -s -- https://panel.example.com
#   # or pre-set RELAYDOCK_PUBLIC_URL / RELAYDOCK_DB_DRIVER / ...
# After the panel is up, prefer:
#   curl -fsSL https://panel.example.com/install/service.sh | sudo bash
# Daily management:
#   sudo rdui
# Optional: RELAYDOCK_SKIP_CHECKSUM=1
set -eu

resolve_script_base() {
  if [ -n "${RELAYDOCK_SCRIPT_BASE:-}" ]; then
    return 0
  fi
  if [ -n "${RELAYDOCK_PANEL_URL:-}" ]; then
    RELAYDOCK_SCRIPT_BASE="${RELAYDOCK_PANEL_URL%/}/install"
  else
    RELAYDOCK_SCRIPT_BASE="https://raw.githubusercontent.com/${REPO}/main/relaydock"
  fi
  export RELAYDOCK_SCRIPT_BASE
}

REPO="${RELAYDOCK_REPO:-SsCat999/SsScripts}"
VERSION="${RELAYDOCK_VERSION:-v0.1.23}"
PREFIX="${RELAYDOCK_PREFIX:-/opt/relaydock}"
BIN_DIR="${PREFIX}/bin"
DATA_DIR="${PREFIX}/data"
BACKUP_DIR="${PREFIX}/backups"
RELEASES_DIR="${PREFIX}/releases"
ENV_DIR="${RELAYDOCK_ENV_DIR:-/etc/relaydock}"
ENV_FILE="${ENV_DIR}/service.env"
UNIT_NAME="rd-server"
UNIT_FILE="/etc/systemd/system/${UNIT_NAME}.service"
SERVICE_USER="${RELAYDOCK_SERVICE_USER:-relaydock}"
BINARY_NAME="rd-server"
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
  ensure_panel_listen "${RELAYDOCK_LISTEN:-127.0.0.1:8080}"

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

random_hex() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 16
  elif [ -r /dev/urandom ]; then
    od -An -N16 -tx1 /dev/urandom | tr -d ' \n'
  else
    date +%s%N | tr -cd '0-9a-f'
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
    return 0
  fi
  if command -v netstat >/dev/null 2>&1; then
    netstat -lntp 2>/dev/null | awk -v port="${port}" '
      $1 ~ /^tcp/ {
        addr = $4
        n = split(addr, parts, ":")
        if (parts[n] == port) print
      }
    '
  fi
}

pid_belongs_to_prefix() {
  pid="$1"
  prefix="$2"
  exe="$(readlink "/proc/${pid}/exe" 2>/dev/null || true)"
  cmd=""
  if [ -r "/proc/${pid}/cmdline" ]; then
    cmd="$(tr '\0' ' ' < "/proc/${pid}/cmdline" 2>/dev/null || true)"
  fi
  case "${exe}" in
    "${prefix}"/*) return 0 ;;
  esac
  case "${cmd}" in
    *"${prefix}/"*) return 0 ;;
  esac
  return 1
}

tcp_port_owned_by() {
  port="$1"
  unit="$2"
  prefix="$3"
  if [ -n "${unit}" ] && command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet "${unit}"; then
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
      if pid_belongs_to_prefix "${pid}" "${prefix}"; then
        return 0
      fi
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
      echo "监听地址无效: ${listen}" >&2
      exit 1
    fi
    if ! tcp_port_listening "${port}"; then
      RELAYDOCK_LISTEN="${listen}"
      export RELAYDOCK_LISTEN
      return 0
    fi
    if tcp_port_owned_by "${port}" "rd-server" "${PREFIX}"; then
      echo "监听端口 ${port} 当前由本程序占用，继续使用。"
      RELAYDOCK_LISTEN="${listen}"
      export RELAYDOCK_LISTEN
      return 0
    fi
    echo "端口 ${port} 已被占用，面板无法监听 ${listen}。" >&2
    echo "请更改监听端口后再继续。" >&2
    describe_tcp_port_owner "${port}" >&2 || true
    if can_prompt && [ "${RELAYDOCK_NONINTERACTIVE:-0}" != "1" ]; then
      prompt "新的监听端口" ""
      if port_is_number "${REPLY}"; then
        listen="${host}:${REPLY}"
        continue
      fi
      echo "端口必须是 1-65535 的数字。" >&2
      continue
    fi
    echo "请设置 RELAYDOCK_LISTEN=${host}:新端口 后重新运行安装。" >&2
    exit 1
  done
}

apply_panel_listen() {
  listen="${1:-127.0.0.1:8080}"
  current=""
  if [ -f "${ENV_FILE}" ]; then
    current="$(env_value "${ENV_FILE}" RELAYDOCK_LISTEN)"
  fi
  ensure_panel_listen "${listen}"
  if [ -f "${ENV_FILE}" ] && [ -n "${current}" ] && [ "${RELAYDOCK_LISTEN}" != "${current}" ]; then
    set_env_value RELAYDOCK_LISTEN "${RELAYDOCK_LISTEN}"
    case "${RELAYDOCK_LISTEN}" in
      127.0.0.1:*|localhost:*) set_env_value RELAYDOCK_TRUST_PROXY true ;;
      *) set_env_value RELAYDOCK_TRUST_PROXY false ;;
    esac
    echo "已把 ${ENV_FILE} 的监听地址改为 ${RELAYDOCK_LISTEN}"
  fi
}

sqlite_site_value() {
  db_path="$1"
  field="$2"
  if [ ! -f "${db_path}" ]; then
    return 1
  fi
  if command -v sqlite3 >/dev/null 2>&1; then
    sqlite3 "${db_path}" "SELECT ${field} FROM site_settings WHERE id = 1 LIMIT 1;" 2>/dev/null && return 0
  fi
  if command -v python3 >/dev/null 2>&1; then
    python3 - "${db_path}" "${field}" <<'PY'
import sqlite3
import sys

db_path, field = sys.argv[1], sys.argv[2]
if field not in ("admin_path", "public_url"):
    raise SystemExit(1)
connection = sqlite3.connect(db_path)
try:
    row = connection.execute(
        f"SELECT {field} FROM site_settings WHERE id = 1 LIMIT 1"
    ).fetchone()
finally:
    connection.close()
print("" if not row or row[0] is None else row[0])
PY
    return 0
  fi
  return 1
}

mysql_site_value() {
  field="$1"
  host="$(env_value "${ENV_FILE}" RELAYDOCK_MYSQL_HOST)"
  port="$(env_value "${ENV_FILE}" RELAYDOCK_MYSQL_PORT)"
  user="$(env_value "${ENV_FILE}" RELAYDOCK_MYSQL_USER)"
  password="$(env_value "${ENV_FILE}" RELAYDOCK_MYSQL_PASSWORD)"
  database="$(env_value "${ENV_FILE}" RELAYDOCK_MYSQL_DATABASE)"
  host="${host:-127.0.0.1}"
  port="${port:-3306}"
  database="${database:-relaydock}"
  mysql_bin=""
  if command -v mysql >/dev/null 2>&1; then
    mysql_bin="mysql"
  elif command -v mariadb >/dev/null 2>&1; then
    mysql_bin="mariadb"
  elif [ -x /www/server/mysql/bin/mysql ]; then
    mysql_bin="/www/server/mysql/bin/mysql"
  elif [ -x /www/server/mysql/bin/mariadb ]; then
    mysql_bin="/www/server/mysql/bin/mariadb"
  else
    return 1
  fi
  MYSQL_PWD="${password}" "${mysql_bin}" -N -B -h "${host}" -P "${port}" -u "${user}" "${database}" \
    -e "SELECT ${field} FROM site_settings WHERE id = 1 LIMIT 1;" 2>/dev/null
}

site_setting() {
  field="$1"
  case "${field}" in
    admin_path|public_url) ;;
    *) return 1 ;;
  esac
  driver="$(env_value "${ENV_FILE}" RELAYDOCK_DB_DRIVER)"
  driver="${driver:-sqlite}"
  case "${driver}" in
    mysql|mariadb)
      mysql_site_value "${field}"
      ;;
    *)
      db_path="$(env_value "${ENV_FILE}" RELAYDOCK_DB_PATH)"
      if [ -z "${db_path}" ]; then
        data_dir="$(env_value "${ENV_FILE}" RELAYDOCK_DATA_DIR)"
        db_path="${data_dir:-/opt/relaydock/data}/relaydock.db"
      fi
      sqlite_site_value "${db_path}" "${field}"
      ;;
  esac
}

admin_login_url() {
  public_url="$(site_setting public_url 2>/dev/null || true)"
  if [ -z "${public_url}" ]; then
    public_url="$(env_value "${ENV_FILE}" RELAYDOCK_PUBLIC_URL)"
  fi
  admin_path="$(site_setting admin_path 2>/dev/null || true)"
  if [ -z "${admin_path}" ]; then
    admin_path="$(env_value "${ENV_FILE}" RELAYDOCK_ADMIN_PATH)"
  fi
  if [ -z "${admin_path}" ] && command -v journalctl >/dev/null 2>&1; then
    admin_url="$(journalctl -u rd-server --no-pager -o cat 2>/dev/null | awk '
      /management entry initialized/ {
        if (match($0, /"url":"[^"]+"/)) {
          url = substr($0, RSTART + 7, RLENGTH - 8)
        }
      }
      END { if (url != "") print url }
    ')"
    if [ -n "${admin_url}" ]; then
      printf '%s\n' "${admin_url}"
      return 0
    fi
  fi
  public_url="${public_url%/}"
  case "${admin_path}" in
    "") return 1 ;;
    /*) ;;
    *) admin_path="/${admin_path}" ;;
  esac
  if [ -z "${public_url}" ]; then
    printf '%s/\n' "${admin_path}"
  else
    printf '%s%s/\n' "${public_url}" "${admin_path}"
  fi
}

print_login_info() {
  if [ ! -f "${ENV_FILE}" ]; then
    echo "未找到面板配置: ${ENV_FILE}"
    return 1
  fi
  public_url="$(site_setting public_url 2>/dev/null || true)"
  if [ -z "${public_url}" ]; then
    public_url="$(env_value "${ENV_FILE}" RELAYDOCK_PUBLIC_URL)"
  fi
  listen_val="$(env_value "${ENV_FILE}" RELAYDOCK_LISTEN)"
  username="$(env_value "${ENV_FILE}" RELAYDOCK_ADMIN_USERNAME)"
  password="$(env_value "${ENV_FILE}" RELAYDOCK_ADMIN_PASSWORD)"
  username="${username:-admin}"
  echo "管理端地址: $(admin_login_url 2>/dev/null || echo 未能读取，请确认 rd-server 已启动)"
  if [ -n "${public_url}" ]; then
    echo "用户中心: ${public_url%/}/portal/"
  fi
  echo "监听: ${listen_val:-未知}"
  echo "端口: $(listen_port "${listen_val:-}")"
  echo "用户名: ${username}"
  if [ -n "${password}" ]; then
    echo "密码: ${password}"
  else
    echo "密码: 配置文件中没有保存，请使用当前后台密码"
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

backup_before_update() {
  if [ ! -f "${ENV_FILE}" ]; then
    return 0
  fi
  stamp="$(date +%Y%m%d-%H%M%S)"
  dest="${BACKUP_DIR}/pre-update-${stamp}"
  mkdir -p "${dest}"
  cp -a "${ENV_FILE}" "${dest}/service.env"
  db_path="$(awk -F= '/^RELAYDOCK_DB_PATH=/{print $2; exit}' "${ENV_FILE}" || true)"
  if [ -z "${db_path}" ]; then
    db_path="${DATA_DIR}/relaydock.db"
  fi
  if [ -f "${db_path}" ]; then
    cp -a "${db_path}" "${dest}/relaydock.db"
  fi
  if [ -x "${BIN_DIR}/${BINARY_NAME}" ]; then
    cp -a "${BIN_DIR}/${BINARY_NAME}" "${dest}/${BINARY_NAME}"
  fi
  echo "Backed up panel config to ${dest}"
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

download_verified_asset() {
  asset="$1"
  tmp_file="$2"
  checksum_file="$3"
  download_url="${PACKAGE_BASE}/${asset}"
  echo "Downloading ${download_url}"
  if ! download "${download_url}" "${tmp_file}"; then
    return 1
  fi
  if [ "${RELAYDOCK_SKIP_CHECKSUM:-0}" = "1" ]; then
    echo "Skipped checksum verification (RELAYDOCK_SKIP_CHECKSUM=1)."
    return 0
  fi
  if ! download "${download_url}.sha256" "${checksum_file}"; then
    echo "Checksum file missing: ${download_url}.sha256" >&2
    return 1
  fi
  expected_hash="$(awk 'NR == 1 { print $1 }' "${checksum_file}")"
  actual_hash="$(sha256_of "${tmp_file}")"
  if [ -z "${expected_hash}" ] || [ -z "${actual_hash}" ]; then
    echo "Unable to verify checksum for ${asset}; install sha256sum or shasum." >&2
    return 1
  fi
  if [ "${expected_hash}" != "${actual_hash}" ]; then
    echo "Checksum verification failed for ${asset}" >&2
    return 1
  fi
  echo "Checksum OK"
  return 0
}

install_binary() {
  ASSET="${BINARY_NAME}-${OS}-${ARCH}"
  TMP_FILE="$(mktemp "${TMPDIR:-/tmp}/rd-server.XXXXXX")"
  CHECKSUM_FILE="${TMP_FILE}.sha256"
  trap 'rm -f "${TMP_FILE}" "${CHECKSUM_FILE}"' EXIT INT TERM

  if ! download_verified_asset "${ASSET}" "${TMP_FILE}" "${CHECKSUM_FILE}"; then
    echo "Unable to download ${ASSET}" >&2
    echo "Put the package into ${REPO}/packages/${VERSION}/ and push, or set RELAYDOCK_PACKAGE_BASE." >&2
    exit 1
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
  firewall_tmp="$(mktemp "${TMPDIR:-/tmp}/rd-firewall.XXXXXX")"
  firewall_sum="${firewall_tmp}.sha256"
  if ! download_verified_asset "${firewall_asset}" "${firewall_tmp}" "${firewall_sum}"; then
    echo "未找到 ${firewall_asset}，自动放行端口将在下次完整更新后启用。"
    rm -f "${firewall_tmp}" "${firewall_sum}"
    return 0
  fi
  install -m 0755 "${firewall_tmp}" "${BIN_DIR}/rd-firewall"
  chown root:root "${BIN_DIR}/rd-firewall"
  rm -f "${firewall_tmp}" "${firewall_sum}"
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
    proxy_set_header Authorization $http_authorization;
    proxy_set_header X-RelayDock-Node $http_x_relaydock_node;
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
    proxy_set_header Authorization $http_authorization;
    proxy_set_header X-RelayDock-Node $http_x_relaydock_node;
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
  if [ -n "${script_dir}" ] && [ -f "${script_dir}/rdui.sh" ]; then
    ctl_src="${script_dir}/rdui.sh"
  elif [ -n "${script_dir}" ] && [ -f "${script_dir}/ctl.sh" ]; then
    ctl_src="${script_dir}/ctl.sh"
  fi
  if [ -n "${ctl_src}" ]; then
    install -m 0755 "${ctl_src}" /usr/local/bin/rdui
  else
    tmp="$(mktemp)"
    resolve_script_base
    if download "${RELAYDOCK_SCRIPT_BASE}/rdui.sh" "${tmp}" 2>/dev/null \
      || download "${RELAYDOCK_SCRIPT_BASE}/ctl.sh" "${tmp}" 2>/dev/null \
      || download "https://raw.githubusercontent.com/${REPO}/main/relaydock/rdui.sh" "${tmp}" 2>/dev/null \
      || download "https://raw.githubusercontent.com/${REPO}/main/relaydock/ctl.sh" "${tmp}"; then
      install -m 0755 "${tmp}" /usr/local/bin/rdui
    fi
    rm -f "${tmp}"
  fi
  if [ -x /usr/local/bin/rdui ]; then
    ln -sfn /usr/local/bin/rdui /usr/bin/rdui
    rm -f /usr/local/bin/rd-s /usr/bin/rd-s /usr/local/bin/rds /usr/bin/rds /usr/local/bin/relaydock /usr/bin/relaydock
    if [ -d /etc/profile.d ]; then
      cat > /etc/profile.d/rdui.sh <<'EOF'
# RelayDock management CLI
export PATH="/usr/local/bin:/usr/bin:${PATH}"
EOF
      chmod 0644 /etc/profile.d/rdui.sh
      rm -f /etc/profile.d/relaydock.sh
    fi
    echo "管理命令: sudo rdui"
  fi
}

start_service() {
  if ! command -v systemctl >/dev/null 2>&1; then
    echo "systemd not found; binary and env are installed, start the service manually." >&2
    return 0
  fi
  systemctl daemon-reload
  systemctl enable "${UNIT_NAME}" >/dev/null
  if [ "${RELAYDOCK_SKIP_START:-0}" = "1" ]; then
    echo "Skipped start (RELAYDOCK_SKIP_START=1)."
    return 0
  fi
  systemctl restart "${UNIT_NAME}"
  sleep 1
  if systemctl is-active --quiet "${UNIT_NAME}"; then
    echo "Service is active."
  else
    echo "Service failed to start. Recent logs:" >&2
    journalctl -u "${UNIT_NAME}" -n 40 --no-pager >&2 || true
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
  print_login_info
  echo "日常管理: sudo rdui"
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
  resolve_script_base
  parse_args "$@"
  need_root
  configure_interactive
  detect_arch
  ensure_user
  ensure_dirs
  load_db_driver
  if [ -f "${ENV_FILE}" ]; then
    backup_before_update
  fi
  if [ -f "${ENV_FILE}" ]; then
    apply_panel_listen "$(env_value "${ENV_FILE}" RELAYDOCK_LISTEN)"
  else
    apply_panel_listen "${RELAYDOCK_LISTEN:-127.0.0.1:8080}"
  fi
  write_env_if_missing
  # Refresh DB_DRIVER after possible first-time write.
  load_db_driver
  write_unit
  install_binary
  install_firewall_helper
  install_ctl
  apply_panel_listen "$(env_value "${ENV_FILE}" RELAYDOCK_LISTEN)"
  start_service
  print_nginx_hint
  echo "Docs: https://github.com/ShunziMe/relaydock/blob/main/docs/BT_PANEL_CN.md"
}

main "$@"
