#!/bin/sh
# Install or upgrade rd-agent (RelayDock node).
#
# Panel-hosted (recommended, URL is injected by the panel):
#   curl -fsSL https://panel.example.com/install/agent.sh | sudo bash -s -- 1 'TOKEN'
# Same VPS as panel:
#   curl -fsSL https://panel.example.com/install/agent.sh | sudo bash -s -- local 1 'TOKEN'
# Legacy / GitHub bootstrap:
#   curl -fsSL .../install-agent.sh | sudo bash -s -- https://panel.example.com 1 'TOKEN'
#   curl -fsSL .../install-agent.sh | sudo bash -s -- update
#   curl -fsSL .../install-agent.sh | sudo bash -s -- uninstall
#
# Adapter, users and proxy config are dispatched by the panel after the agent starts.
# Also accepts env: SERVER / NODE / TOKEN (or RELAYDOCK_AGENT_*).
# Optional: RELAYDOCK_VERSION, RELAYDOCK_PACKAGE_BASE, RELAYDOCK_SKIP_START=1
#           RELAYDOCK_SKIP_CHECKSUM=1, RELAYDOCK_PURGE=1
set -eu

REPO="${RELAYDOCK_REPO:-SsCat999/SsScripts}"
VERSION="${RELAYDOCK_VERSION:-v0.1.23}"
PREFIX="${RELAYDOCK_AGENT_PREFIX:-/opt/relaydock-agent}"
BIN_DIR="${PREFIX}/bin"
DATA_DIR="${PREFIX}/data"
RELEASES_DIR="${PREFIX}/releases"
BACKUP_DIR="${PREFIX}/backups"
ENV_DIR="${RELAYDOCK_ENV_DIR:-/etc/relaydock}"
ENV_FILE="${ENV_DIR}/agent.env"
UNIT_NAME="rd-agent"
UNIT_FILE="/etc/systemd/system/${UNIT_NAME}.service"
SERVICE_USER="${RELAYDOCK_SERVICE_USER:-relaydock}"
BINARY_NAME="rd-agent"
PACKAGE_BASE="${RELAYDOCK_PACKAGE_BASE:-https://raw.githubusercontent.com/${REPO}/main/packages/${VERSION}}"
GITHUB_TOKEN="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
COLOCATED="${RELAYDOCK_COLOCATED:-0}"
SERVICE_LISTEN="${RELAYDOCK_LISTEN:-127.0.0.1:8080}"
LOCAL_API_URL="http://${SERVICE_LISTEN}"
ACTION="install"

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

# Short aliases + positional:
#   bash -s -- <node_id> <token>
#   bash -s -- <server|local> <node_id> <token>
#   bash -s -- install|update|uninstall [...]
parse_args() {
  if [ -n "${SERVER:-}" ] && [ -z "${RELAYDOCK_AGENT_SERVER:-}" ]; then
    RELAYDOCK_AGENT_SERVER="${SERVER}"
  fi
  if [ -n "${NODE:-}" ] && [ -z "${RELAYDOCK_AGENT_NODE_ID:-}" ]; then
    RELAYDOCK_AGENT_NODE_ID="${NODE}"
  fi
  if [ -n "${TOKEN:-}" ] && [ -z "${RELAYDOCK_AGENT_TOKEN:-}" ]; then
    RELAYDOCK_AGENT_TOKEN="${TOKEN}"
  fi
  case "${1:-}" in
    install|update|uninstall|remove)
      ACTION="${1}"
      shift
      ;;
  esac
  if [ "${ACTION}" = "remove" ]; then
    ACTION="uninstall"
  fi
  if [ "$#" -ge 3 ]; then
    RELAYDOCK_AGENT_SERVER="${1}"
    RELAYDOCK_AGENT_NODE_ID="${2}"
    RELAYDOCK_AGENT_TOKEN="${3}"
  elif [ "$#" -ge 2 ]; then
    RELAYDOCK_AGENT_NODE_ID="${1}"
    RELAYDOCK_AGENT_TOKEN="${2}"
    if [ -z "${RELAYDOCK_AGENT_SERVER:-}" ]; then
      if [ "${RELAYDOCK_COLOCATED:-0}" = "1" ]; then
        RELAYDOCK_AGENT_SERVER="local"
      else
        RELAYDOCK_AGENT_SERVER="${RELAYDOCK_PANEL_URL:-}"
      fi
    fi
  elif [ "$#" -ge 1 ]; then
    echo "Usage: bash -s -- <node_id> <token>" >&2
    echo "   or: bash -s -- <server|local> <node_id> <token>" >&2
    echo "   or: bash -s -- update|uninstall" >&2
    exit 1
  fi
  case "${RELAYDOCK_AGENT_SERVER:-}" in
    local|LOCAL|colocated|COLOCATED|same|SAME)
      COLOCATED=1
      RELAYDOCK_COLOCATED=1
      RELAYDOCK_AGENT_SERVER="${LOCAL_API_URL}"
      ;;
  esac
  if [ "${RELAYDOCK_COLOCATED:-0}" = "1" ]; then
    COLOCATED=1
    if [ -z "${RELAYDOCK_AGENT_SERVER:-}" ]; then
      RELAYDOCK_AGENT_SERVER="${LOCAL_API_URL}"
    fi
  fi
  if [ "${ACTION}" = "install" ] && [ -f "${ENV_FILE}" ] && [ -z "${RELAYDOCK_AGENT_TOKEN:-}" ]; then
    ACTION="update"
  fi
  # One-click defaults: managed proxy on. Empty stats listen uses the default loopback address; the panel node setting decides whether collection starts.
  : "${RELAYDOCK_AGENT_PROXY_MANAGED:=true}"
  : "${RELAYDOCK_AGENT_SINGBOX_BIN:=sing-box}"
  : "${RELAYDOCK_AGENT_XRAY_BIN:=xray}"
  if [ -z "${RELAYDOCK_AGENT_STATS_LISTEN+x}" ]; then
    RELAYDOCK_AGENT_STATS_LISTEN=""
  fi
  export RELAYDOCK_AGENT_SERVER RELAYDOCK_AGENT_NODE_ID RELAYDOCK_AGENT_TOKEN
  export RELAYDOCK_AGENT_PROXY_MANAGED
  export RELAYDOCK_AGENT_SINGBOX_BIN RELAYDOCK_AGENT_XRAY_BIN RELAYDOCK_AGENT_STATS_LISTEN
  export RELAYDOCK_COLOCATED COLOCATED ACTION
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
      echo "This installer only supports Linux." >&2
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

env_file_value() {
  key="$1"
  [ -f "${ENV_FILE}" ] || return 0
  awk -F= -v key="${key}" '$1 == key { print substr($0, index($0, "=") + 1); exit }' "${ENV_FILE}"
}

listen_port() {
  listen="$1"
  case "${listen}" in
    *:*) printf '%s\n' "${listen##*:}" ;;
    *) printf '%s\n' "${listen}" ;;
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

collect_saved_listen_ports() {
  proxy_dir="${DATA_DIR}/proxy"
  [ -d "${proxy_dir}" ] || return 0
  for cfg in "${proxy_dir}"/*.json; do
    [ -f "${cfg}" ] || continue
    awk '
      {
        while (match($0, /"(listen_port|port)"[[:space:]]*:[[:space:]]*[0-9]+/)) {
          value = substr($0, RSTART, RLENGTH)
          sub(/^.*:[[:space:]]*/, "", value)
          print value
          $0 = substr($0, RSTART + RLENGTH)
        }
      }
    ' "${cfg}"
  done
}

warn_occupied_agent_ports() {
  stats="${RELAYDOCK_AGENT_STATS_LISTEN:-}"
  if [ -z "${stats}" ]; then
    stats="$(env_file_value RELAYDOCK_AGENT_STATS_LISTEN)"
  fi
  if [ -n "${stats}" ]; then
    stats_port="$(listen_port "${stats}")"
    if port_is_number "${stats_port}" && tcp_port_listening "${stats_port}"; then
      if tcp_port_owned_by "${stats_port}" "rd-agent" "${PREFIX}"; then
        echo "统计监听端口 ${stats_port} 当前由本程序占用，继续使用。"
      else
        echo "统计监听端口 ${stats_port} 已被占用，请更改 RELAYDOCK_AGENT_STATS_LISTEN 后再安装。" >&2
        describe_tcp_port_owner "${stats_port}" >&2 || true
        exit 1
      fi
    fi
  fi

  seen=""
  for port in $(collect_saved_listen_ports); do
    port_is_number "${port}" || continue
    case " ${seen} " in
      *" ${port} "*) continue ;;
    esac
    seen="${seen} ${port}"
    if ! tcp_port_listening "${port}"; then
      continue
    fi
    if tcp_port_owned_by "${port}" "rd-agent" "${PREFIX}"; then
      echo "节点监听端口 ${port} 当前由本程序占用，继续使用。"
      continue
    fi
    echo "节点监听端口 ${port} 已被占用，请到面板把该节点端口改成其他端口。" >&2
    describe_tcp_port_owner "${port}" >&2 || true
  done
}

ensure_user() {
  if ! id "${SERVICE_USER}" >/dev/null 2>&1; then
    useradd --system --home "${PREFIX}" --shell /usr/sbin/nologin "${SERVICE_USER}" \
      || useradd --system --home "${PREFIX}" --shell /sbin/nologin "${SERVICE_USER}"
  fi
}

ensure_dirs() {
  mkdir -p "${BIN_DIR}" "${DATA_DIR}" "${RELEASES_DIR}" "${BACKUP_DIR}" "${ENV_DIR}"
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
  cp -a "${ENV_FILE}" "${dest}/agent.env"
  if [ -x "${BIN_DIR}/${BINARY_NAME}" ]; then
    cp -a "${BIN_DIR}/${BINARY_NAME}" "${dest}/${BINARY_NAME}"
  fi
  echo "Backed up agent config to ${dest}"
}

write_unit() {
  after_deps="network-online.target"
  wants_deps="network-online.target"
  if [ "${COLOCATED}" = "1" ]; then
    panel_unit="rd-server.service"
    after_deps="network-online.target ${panel_unit}"
    wants_deps="network-online.target ${panel_unit}"
  fi
  cat > "${UNIT_FILE}" <<EOF
[Unit]
Description=RelayDock rd-agent
Documentation=https://github.com/${REPO}
After=${after_deps}
Wants=${wants_deps}

[Service]
Type=simple
User=${SERVICE_USER}
Group=${SERVICE_USER}
WorkingDirectory=${PREFIX}
EnvironmentFile=${ENV_FILE}
ExecStart=${BIN_DIR}/${BINARY_NAME}
Restart=always
RestartSec=5s
TimeoutStopSec=15s
LimitNOFILE=65536
NoNewPrivileges=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOF
  chmod 0644 "${UNIT_FILE}"
}

upsert_env_value() {
  key="$1"
  value="$2"
  tmp="$(mktemp "${ENV_FILE}.tmp.XXXXXX")"
  if [ -f "${ENV_FILE}" ]; then
    awk -v key="${key}" -v value="${value}" '
      BEGIN { prefix = key "="; done = 0 }
      index($0, prefix) == 1 { print prefix value; done = 1; next }
      { print }
      END { if (!done) print prefix value }
    ' "${ENV_FILE}" > "${tmp}"
  else
    printf '%s=%s\n' "${key}" "${value}" > "${tmp}"
  fi
  mv "${tmp}" "${ENV_FILE}"
}

write_env_if_missing() {
  AGENT_SERVER="${RELAYDOCK_AGENT_SERVER:-}"
  if [ -z "${AGENT_SERVER}" ] && [ "${COLOCATED}" = "1" ]; then
    AGENT_SERVER="${LOCAL_API_URL}"
    echo "Colocated mode: RELAYDOCK_AGENT_SERVER defaulting to ${AGENT_SERVER}"
  fi
  AGENT_NODE_ID="${RELAYDOCK_AGENT_NODE_ID:-}"
  AGENT_TOKEN="${RELAYDOCK_AGENT_TOKEN:-}"

  if [ -f "${ENV_FILE}" ]; then
    if [ -z "${AGENT_SERVER}" ] && [ -z "${AGENT_NODE_ID}" ] && [ -z "${AGENT_TOKEN}" ]; then
      echo "Keeping existing ${ENV_FILE}"
      return 0
    fi
    if [ -n "${AGENT_SERVER}" ]; then
      upsert_env_value RELAYDOCK_AGENT_SERVER "${AGENT_SERVER}"
    fi
    if [ -n "${AGENT_NODE_ID}" ]; then
      upsert_env_value RELAYDOCK_AGENT_NODE_ID "${AGENT_NODE_ID}"
    fi
    if [ -n "${AGENT_TOKEN}" ]; then
      upsert_env_value RELAYDOCK_AGENT_TOKEN "${AGENT_TOKEN}"
    fi
    chmod 0600 "${ENV_FILE}"
    chown root:root "${ENV_FILE}"
    echo "Updated ${ENV_FILE} with the provided panel address, node ID and token."
    return 0
  fi

  if [ -z "${AGENT_SERVER}" ] || [ -z "${AGENT_NODE_ID}" ] || [ -z "${AGENT_TOKEN}" ]; then
    echo "First install requires RELAYDOCK_AGENT_SERVER (or RELAYDOCK_COLOCATED=1), RELAYDOCK_AGENT_NODE_ID and RELAYDOCK_AGENT_TOKEN." >&2
    exit 1
  fi
  umask 077
  {
    echo "RELAYDOCK_AGENT_SERVER=${AGENT_SERVER}"
    echo "RELAYDOCK_AGENT_NODE_ID=${AGENT_NODE_ID}"
    echo "RELAYDOCK_AGENT_TOKEN=${AGENT_TOKEN}"
    echo "RELAYDOCK_AGENT_DATA_DIR=${DATA_DIR}"
    echo "RELAYDOCK_AGENT_PROXY_MANAGED=${RELAYDOCK_AGENT_PROXY_MANAGED:-true}"
    echo "RELAYDOCK_AGENT_SINGBOX_BIN=${RELAYDOCK_AGENT_SINGBOX_BIN:-sing-box}"
    echo "RELAYDOCK_AGENT_XRAY_BIN=${RELAYDOCK_AGENT_XRAY_BIN:-xray}"
    echo "RELAYDOCK_AGENT_STATS_LISTEN=${RELAYDOCK_AGENT_STATS_LISTEN-}"
  } > "${ENV_FILE}"
  chmod 0600 "${ENV_FILE}"
  chown root:root "${ENV_FILE}"
  echo "Wrote ${ENV_FILE}. Adapter and users will be dispatched by the panel."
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
  TMP_FILE="$(mktemp "${TMPDIR:-/tmp}/rd-agent.XXXXXX")"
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
    echo "未找到 ${firewall_asset}，节点端口自动放行将在下次完整更新后启用。"
    rm -f "${firewall_tmp}" "${firewall_sum}"
    return 0
  fi
  install -m 0755 "${firewall_tmp}" "${BIN_DIR}/rd-firewall"
  chown root:root "${BIN_DIR}/rd-firewall"
  rm -f "${firewall_tmp}" "${firewall_sum}"
  cat > /etc/systemd/system/rd-firewall-agent.service <<EOF
[Unit]
Description=RelayDock agent firewall sync
After=network-online.target

[Service]
Type=oneshot
ExecStart=${BIN_DIR}/rd-firewall sync --state ${DATA_DIR}/firewall-desired.json --applied ${DATA_DIR}/firewall-applied.json --status ${DATA_DIR}/firewall-status.json
EOF
  cat > /etc/systemd/system/rd-firewall-agent.path <<EOF
[Unit]
Description=Watch RelayDock agent firewall desired ports

[Path]
PathChanged=${DATA_DIR}/firewall-desired.json
PathModified=${DATA_DIR}/firewall-desired.json
Unit=rd-firewall-agent.service

[Install]
WantedBy=multi-user.target
EOF
  if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload
    systemctl enable --now rd-firewall-agent.path >/dev/null 2>&1 || true
    if [ -f "${DATA_DIR}/firewall-desired.json" ]; then
      systemctl start rd-firewall-agent.service >/dev/null 2>&1 || true
    fi
  fi
  echo "Installed ${BIN_DIR}/rd-firewall"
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
    rm -f /usr/local/bin/rd-a /usr/bin/rd-a /usr/local/bin/rds /usr/bin/rds /usr/local/bin/relaydock /usr/bin/relaydock
    if [ -d /etc/profile.d ]; then
      cat > /etc/profile.d/rdui.sh <<'EOF'
# RelayDock management CLI
export PATH="/usr/local/bin:/usr/bin:${PATH}"
EOF
      chmod 0644 /etc/profile.d/rdui.sh
      rm -f /etc/profile.d/relaydock.sh
    fi
    echo "管理命令: /usr/bin/rdui"
    echo "当前终端如找不到命令，先执行: source /etc/profile.d/rdui.sh; hash -r"
  fi
}

start_service() {
  if ! command -v systemctl >/dev/null 2>&1; then
    echo "systemd not found; start the agent manually." >&2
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
    echo "Agent is active."
  else
    echo "Agent failed to start. Recent logs:" >&2
    journalctl -u "${UNIT_NAME}" -n 40 --no-pager >&2 || true
    exit 1
  fi
  echo "日常管理: sudo rdui"
}

resolve_adapter() {
  adapter="${RELAYDOCK_AGENT_ADAPTER:-}"
  if [ -z "${adapter}" ] && [ -f "${ENV_FILE}" ]; then
    adapter="$(awk -F= '/^RELAYDOCK_AGENT_ADAPTER=/{print $2; exit}' "${ENV_FILE}" || true)"
  fi
  case "$(printf '%s' "${adapter:-sing-box}" | tr '[:upper:]' '[:lower:]')" in
    xray|x-ray) printf 'xray\n' ;;
    *) printf 'sing-box\n' ;;
  esac
}

ensure_proxy_binary() {
  # Cores are installed by the agent after the panel dispatches the node adapter.
  return 0
}

ensure_singbox() {
  bin="${RELAYDOCK_AGENT_SINGBOX_BIN:-sing-box}"
  if command -v "${bin}" >/dev/null 2>&1 || [ -x "${bin}" ]; then
    return 0
  fi
  echo "sing-box not found; installing official release to /usr/local/bin/sing-box"
  case "${ARCH}" in
    amd64|arm64) ;;
    *)
      echo "Cannot auto-install sing-box for arch ${ARCH}" >&2
      exit 1
      ;;
  esac
  latest_file="$(mktemp "${TMPDIR:-/tmp}/sing-box-latest.XXXXXX")"
  if ! download "https://api.github.com/repos/SagerNet/sing-box/releases/latest" "${latest_file}"; then
    echo "Unable to resolve latest sing-box version" >&2
    rm -f "${latest_file}"
    exit 1
  fi
  ver="$(sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' "${latest_file}" | head -n1)"
  rm -f "${latest_file}"
  if [ -z "${ver}" ]; then
    echo "Unable to resolve latest sing-box version" >&2
    exit 1
  fi
  archive="/tmp/sing-box-${ver#v}-linux-${ARCH}.tar.gz"
  download "https://github.com/SagerNet/sing-box/releases/download/${ver}/sing-box-${ver#v}-linux-${ARCH}.tar.gz" "${archive}"
  tar -xzf "${archive}" -C /tmp
  install -m 0755 /tmp/sing-box-*/sing-box /usr/local/bin/sing-box
  if [ -f "${ENV_FILE}" ]; then
    if grep -q '^RELAYDOCK_AGENT_SINGBOX_BIN=' "${ENV_FILE}"; then
      sed -i 's|^RELAYDOCK_AGENT_SINGBOX_BIN=.*|RELAYDOCK_AGENT_SINGBOX_BIN=/usr/local/bin/sing-box|' "${ENV_FILE}"
    else
      echo 'RELAYDOCK_AGENT_SINGBOX_BIN=/usr/local/bin/sing-box' >> "${ENV_FILE}"
    fi
  fi
  RELAYDOCK_AGENT_SINGBOX_BIN=/usr/local/bin/sing-box
  echo "Installed $(/usr/local/bin/sing-box version | head -n1)"
}

ensure_xray() {
  bin="${RELAYDOCK_AGENT_XRAY_BIN:-xray}"
  if command -v "${bin}" >/dev/null 2>&1 || [ -x "${bin}" ]; then
    return 0
  fi
  echo "xray not found; installing official release to /usr/local/bin/xray"
  case "${ARCH}" in
    amd64) xray_asset="Xray-linux-64.zip" ;;
    arm64) xray_asset="Xray-linux-arm64-v8a.zip" ;;
    *)
      echo "Cannot auto-install xray for arch ${ARCH}" >&2
      exit 1
      ;;
  esac
  latest_file="$(mktemp "${TMPDIR:-/tmp}/xray-latest.XXXXXX")"
  if ! download "https://api.github.com/repos/XTLS/Xray-core/releases/latest" "${latest_file}"; then
    echo "Unable to resolve latest xray version" >&2
    rm -f "${latest_file}"
    exit 1
  fi
  ver="$(sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' "${latest_file}" | head -n1)"
  rm -f "${latest_file}"
  if [ -z "${ver}" ]; then
    echo "Unable to resolve latest Xray version" >&2
    exit 1
  fi
  archive="/tmp/${xray_asset}"
  extract_dir="/tmp/xray-extract-$$"
  mkdir -p "${extract_dir}"
  download "https://github.com/XTLS/Xray-core/releases/download/${ver}/${xray_asset}" "${archive}"
  if command -v unzip >/dev/null 2>&1; then
    unzip -o "${archive}" -d "${extract_dir}" >/dev/null
  else
    echo "unzip is required to install Xray. Install unzip and rerun." >&2
    exit 1
  fi
  if [ ! -x "${extract_dir}/xray" ]; then
    echo "Xray binary missing from release archive" >&2
    exit 1
  fi
  install -m 0755 "${extract_dir}/xray" /usr/local/bin/xray
  rm -rf "${extract_dir}" "${archive}"
  if [ -f "${ENV_FILE}" ]; then
    if grep -q '^RELAYDOCK_AGENT_XRAY_BIN=' "${ENV_FILE}"; then
      sed -i 's|^RELAYDOCK_AGENT_XRAY_BIN=.*|RELAYDOCK_AGENT_XRAY_BIN=/usr/local/bin/xray|' "${ENV_FILE}"
    else
      echo 'RELAYDOCK_AGENT_XRAY_BIN=/usr/local/bin/xray' >> "${ENV_FILE}"
    fi
    if grep -q '^RELAYDOCK_AGENT_ADAPTER=' "${ENV_FILE}"; then
      sed -i 's|^RELAYDOCK_AGENT_ADAPTER=.*|RELAYDOCK_AGENT_ADAPTER=xray|' "${ENV_FILE}"
    else
      echo 'RELAYDOCK_AGENT_ADAPTER=xray' >> "${ENV_FILE}"
    fi
  fi
  RELAYDOCK_AGENT_XRAY_BIN=/usr/local/bin/xray
  echo "Installed $(/usr/local/bin/xray version | head -n1)"
}

run_uninstall() {
  need_root
  script_dir="$(CDPATH= cd -- "$(dirname "$0")" 2>/dev/null && pwd || true)"
  if [ -n "${script_dir}" ] && [ -f "${script_dir}/uninstall-agent.sh" ]; then
    sh "${script_dir}/uninstall-agent.sh"
    return
  fi
  resolve_script_base
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "${RELAYDOCK_SCRIPT_BASE}/uninstall-agent.sh" | sh
  else
    wget -qO- "${RELAYDOCK_SCRIPT_BASE}/uninstall-agent.sh" | sh
  fi
}

main() {
  resolve_script_base
  parse_args "$@"
  if [ "${ACTION}" = "uninstall" ]; then
    run_uninstall
    return
  fi
  need_root
  if [ "${ACTION}" = "update" ] && [ ! -f "${ENV_FILE}" ]; then
    echo "No ${ENV_FILE} found. Install the agent first." >&2
    exit 1
  fi
  detect_arch
  ensure_user
  ensure_dirs
  if [ "${ACTION}" = "update" ] || [ -f "${ENV_FILE}" ]; then
    backup_before_update
  fi
  write_env_if_missing
  write_unit
  ensure_proxy_binary
  install_binary
  install_firewall_helper
  install_ctl
  warn_occupied_agent_ports
  start_service
  echo "Done. Start is enough; the panel will dispatch adapter, users and proxy config."
  echo "日常管理: sudo rdui"
}

main "$@"
