#!/bin/sh
# Install or upgrade rd-agent from GitHub Releases.
# Public repo:
#   curl -fsSL https://raw.githubusercontent.com/ShunziMe/relaydock/main/scripts/install-rd-agent.sh | sudo bash
# Private repo (needs a PAT with repo/contents + release read):
#   curl -fsSL -H "Authorization: Bearer $GITHUB_TOKEN" \
#     -H "Accept: application/vnd.github.v3.raw" \
#     "https://api.github.com/repos/ShunziMe/relaydock/contents/scripts/install-rd-agent.sh?ref=main" \
#     | sudo env GITHUB_TOKEN="$GITHUB_TOKEN" bash
# Required on first install:
#   RELAYDOCK_AGENT_SERVER=https://panel.example.com
#   RELAYDOCK_AGENT_NODE_ID=1          # node id from admin UI
#   RELAYDOCK_AGENT_TOKEN=...          # one-time node token from admin UI
# Optional:
#   GITHUB_TOKEN / GH_TOKEN   required for private repos
#   RELAYDOCK_REPO=ShunziMe/relaydock
#   RELAYDOCK_VERSION=latest|v0.1.0
#   RELAYDOCK_AGENT_PROXY_MANAGED=true
#   RELAYDOCK_AGENT_SINGBOX_BIN=/usr/local/bin/sing-box
#   RELAYDOCK_SKIP_START=1
set -eu

REPO="${RELAYDOCK_REPO:-ShunziMe/relaydock}"
VERSION="${RELAYDOCK_VERSION:-latest}"
PREFIX="${RELAYDOCK_AGENT_PREFIX:-/opt/relaydock-agent}"
BIN_DIR="${PREFIX}/bin"
DATA_DIR="${PREFIX}/data"
RELEASES_DIR="${PREFIX}/releases"
ENV_DIR="${RELAYDOCK_ENV_DIR:-/etc/relaydock}"
ENV_FILE="${ENV_DIR}/agent.env"
UNIT_FILE="/etc/systemd/system/rd-agent.service"
SERVICE_USER="${RELAYDOCK_SERVICE_USER:-relaydock}"
BINARY_NAME="rd-agent"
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

warn_occupied_agent_ports() {
  stats="${RELAYDOCK_AGENT_STATS_LISTEN:-}"
  if [ -z "${stats}" ]; then
    stats="$(env_file_value RELAYDOCK_AGENT_STATS_LISTEN)"
  fi
  if [ -n "${stats}" ]; then
    stats_port="$(listen_port "${stats}")"
    if port_is_number "${stats_port}" && tcp_port_listening "${stats_port}"; then
      if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet rd-agent; then
        echo "Stats listen port ${stats_port} is already used by this agent; continuing."
      else
        echo "Stats listen port ${stats_port} is occupied. Change RELAYDOCK_AGENT_STATS_LISTEN and retry." >&2
        describe_tcp_port_owner "${stats_port}" >&2 || true
        exit 1
      fi
    fi
  fi

  proxy_dir="${DATA_DIR}/proxy"
  [ -d "${proxy_dir}" ] || return 0
  seen=""
  for cfg in "${proxy_dir}"/*.json; do
    [ -f "${cfg}" ] || continue
    for port in $(awk '
      {
        while (match($0, /"(listen_port|port)"[[:space:]]*:[[:space:]]*[0-9]+/)) {
          value = substr($0, RSTART, RLENGTH)
          sub(/^.*:[[:space:]]*/, "", value)
          print value
          $0 = substr($0, RSTART + RLENGTH)
        }
      }
    ' "${cfg}"); do
      port_is_number "${port}" || continue
      case " ${seen} " in
        *" ${port} "*) continue ;;
      esac
      seen="${seen} ${port}"
      if ! tcp_port_listening "${port}"; then
        continue
      fi
      if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet rd-agent; then
        echo "Node listen port ${port} is already used by this agent; continuing."
        continue
      fi
      echo "Node listen port ${port} is occupied. Change this node listen port in the panel." >&2
      describe_tcp_port_owner "${port}" >&2 || true
    done
  done
}

ensure_user() {
  if ! id "${SERVICE_USER}" >/dev/null 2>&1; then
    useradd --system --home "${PREFIX}" --shell /usr/sbin/nologin "${SERVICE_USER}" \
      || useradd --system --home "${PREFIX}" --shell /sbin/nologin "${SERVICE_USER}"
  fi
}

ensure_dirs() {
  mkdir -p "${BIN_DIR}" "${DATA_DIR}" "${RELEASES_DIR}" "${ENV_DIR}"
  chown -R "${SERVICE_USER}:${SERVICE_USER}" "${PREFIX}"
  chmod 0750 "${DATA_DIR}"
  chmod 0755 "${BIN_DIR}" "${RELEASES_DIR}"
  chmod 0750 "${ENV_DIR}"
}

write_unit() {
  cat > "${UNIT_FILE}" <<EOF
[Unit]
Description=RelayDock rd-agent
Documentation=https://github.com/${REPO}
After=network-online.target
Wants=network-online.target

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
    echo "First install requires RELAYDOCK_AGENT_SERVER, RELAYDOCK_AGENT_NODE_ID and RELAYDOCK_AGENT_TOKEN." >&2
    exit 1
  fi
  umask 077
  {
    echo "RELAYDOCK_AGENT_SERVER=${AGENT_SERVER}"
    echo "RELAYDOCK_AGENT_NODE_ID=${AGENT_NODE_ID}"
    echo "RELAYDOCK_AGENT_TOKEN=${AGENT_TOKEN}"
    echo "RELAYDOCK_AGENT_DATA_DIR=${DATA_DIR}"
    echo "RELAYDOCK_AGENT_PROXY_MANAGED=${RELAYDOCK_AGENT_PROXY_MANAGED:-false}"
    echo "RELAYDOCK_AGENT_SINGBOX_BIN=${RELAYDOCK_AGENT_SINGBOX_BIN:-sing-box}"
    echo "RELAYDOCK_AGENT_XRAY_BIN=${RELAYDOCK_AGENT_XRAY_BIN:-xray}"
    echo "RELAYDOCK_AGENT_STATS_LISTEN=${RELAYDOCK_AGENT_STATS_LISTEN-}"
  } > "${ENV_FILE}"
  chmod 0600 "${ENV_FILE}"
  chown root:root "${ENV_FILE}"
  echo "Wrote ${ENV_FILE}"
}

install_binary() {
  ASSET="${BINARY_NAME}-${OS}-${ARCH}"
  if [ "${VERSION}" = "latest" ]; then
    DOWNLOAD_URL="https://github.com/${REPO}/releases/latest/download/${ASSET}"
  else
    DOWNLOAD_URL="https://github.com/${REPO}/releases/download/${VERSION}/${ASSET}"
  fi

  TMP_FILE="$(mktemp "${TMPDIR:-/tmp}/rd-agent.XXXXXX")"
  CHECKSUM_FILE="${TMP_FILE}.sha256"
  trap 'rm -f "${TMP_FILE}" "${CHECKSUM_FILE}"' EXIT INT TERM

  echo "Downloading ${DOWNLOAD_URL}"
  if ! download "${DOWNLOAD_URL}" "${TMP_FILE}"; then
    echo "Unable to download ${DOWNLOAD_URL}" >&2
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
  else
    echo "Checksum file was not available; continuing without verification." >&2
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
  if [ "${VERSION}" = "latest" ]; then
    download_url="https://github.com/${REPO}/releases/latest/download/${firewall_asset}"
  else
    download_url="https://github.com/${REPO}/releases/download/${VERSION}/${firewall_asset}"
  fi
  firewall_tmp="$(mktemp "${TMPDIR:-/tmp}/rd-firewall.XXXXXX")"
  if ! download "${download_url}" "${firewall_tmp}"; then
    echo "未找到 ${firewall_asset}，节点端口自动放行将在下次完整更新后启用。"
    rm -f "${firewall_tmp}"
    return 0
  fi
  install -m 0755 "${firewall_tmp}" "${BIN_DIR}/rd-firewall"
  chown root:root "${BIN_DIR}/rd-firewall"
  rm -f "${firewall_tmp}"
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

start_service() {
  if ! command -v systemctl >/dev/null 2>&1; then
    echo "systemd not found; start the agent manually." >&2
    return 0
  fi
  systemctl daemon-reload
  systemctl enable rd-agent >/dev/null
  if [ "${RELAYDOCK_SKIP_START:-0}" = "1" ]; then
    echo "Skipped start (RELAYDOCK_SKIP_START=1)."
    return 0
  fi
  systemctl restart rd-agent
  sleep 1
  if systemctl is-active --quiet rd-agent; then
    echo "Agent is active."
  else
    echo "Agent failed to start. Recent logs:" >&2
    journalctl -u rd-agent -n 40 --no-pager >&2 || true
    exit 1
  fi
}

main() {
  need_root
  detect_arch
  ensure_user
  ensure_dirs
  write_env_if_missing
  write_unit
  install_binary
  install_firewall_helper
  warn_occupied_agent_ports
  start_service
  echo "Done. Check node status in the admin console."
}

main "$@"
