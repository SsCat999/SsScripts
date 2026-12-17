#!/bin/sh
# Install or upgrade relaydock-agent.
#
# Short form (recommended):
#   curl -fsSL https://panel.example.com/install/agent.sh | sudo bash -s -- https://panel.example.com 1 'TOKEN' sing-box
#   curl -fsSL https://panel.example.com/install/agent.sh | sudo bash -s -- https://panel.example.com 1 'TOKEN' xray
# Same VPS as panel:
#   curl -fsSL https://panel.example.com/install/agent.sh | sudo bash -s -- local 1 'TOKEN' xray
#
# Also accepts env: SERVER / NODE / TOKEN / ADAPTER (or RELAYDOCK_AGENT_*).
# Optional: RELAYDOCK_VERSION, RELAYDOCK_PACKAGE_BASE, RELAYDOCK_SKIP_START=1
set -eu

REPO="${RELAYDOCK_REPO:-SsCat999/SsScripts}"
VERSION="${RELAYDOCK_VERSION:-v0.1.11}"
PREFIX="${RELAYDOCK_AGENT_PREFIX:-/opt/relaydock-agent}"
BIN_DIR="${PREFIX}/bin"
DATA_DIR="${PREFIX}/data"
RELEASES_DIR="${PREFIX}/releases"
ENV_DIR="${RELAYDOCK_ENV_DIR:-/etc/relaydock}"
ENV_FILE="${ENV_DIR}/agent.env"
UNIT_FILE="/etc/systemd/system/relaydock-agent.service"
SERVICE_USER="${RELAYDOCK_SERVICE_USER:-relaydock}"
BINARY_NAME="relaydock-agent"
PACKAGE_BASE="${RELAYDOCK_PACKAGE_BASE:-https://raw.githubusercontent.com/${REPO}/main/packages/${VERSION}}"
GITHUB_TOKEN="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
COLOCATED="${RELAYDOCK_COLOCATED:-0}"
SERVICE_LISTEN="${RELAYDOCK_LISTEN:-127.0.0.1:8080}"
LOCAL_API_URL="http://${SERVICE_LISTEN}"

# Short aliases + positional: bash -s -- <server|local> <node_id> <token> [sing-box|xray]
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
  if [ -n "${ADAPTER:-}" ] && [ -z "${RELAYDOCK_AGENT_ADAPTER:-}" ]; then
    RELAYDOCK_AGENT_ADAPTER="${ADAPTER}"
  fi
  if [ "$#" -ge 3 ]; then
    RELAYDOCK_AGENT_SERVER="${1}"
    RELAYDOCK_AGENT_NODE_ID="${2}"
    RELAYDOCK_AGENT_TOKEN="${3}"
  elif [ "$#" -ge 1 ]; then
    echo "Usage: bash -s -- <server|local> <node_id> <token> [sing-box|xray]" >&2
    exit 1
  fi
  if [ "$#" -ge 4 ] && [ -n "${4}" ]; then
    RELAYDOCK_AGENT_ADAPTER="${4}"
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
  fi
  case "$(printf '%s' "${RELAYDOCK_AGENT_ADAPTER:-sing-box}" | tr '[:upper:]' '[:lower:]')" in
    xray|x-ray) RELAYDOCK_AGENT_ADAPTER="xray" ;;
    *) RELAYDOCK_AGENT_ADAPTER="sing-box" ;;
  esac
  # One-click defaults: managed proxy on; empty stats listen is safer for stock builds.
  : "${RELAYDOCK_AGENT_PROXY_MANAGED:=true}"
  : "${RELAYDOCK_AGENT_SINGBOX_BIN:=sing-box}"
  : "${RELAYDOCK_AGENT_XRAY_BIN:=xray}"
  if [ -z "${RELAYDOCK_AGENT_STATS_LISTEN+x}" ]; then
    RELAYDOCK_AGENT_STATS_LISTEN=""
  fi
  export RELAYDOCK_AGENT_SERVER RELAYDOCK_AGENT_NODE_ID RELAYDOCK_AGENT_TOKEN
  export RELAYDOCK_AGENT_ADAPTER RELAYDOCK_AGENT_PROXY_MANAGED
  export RELAYDOCK_AGENT_SINGBOX_BIN RELAYDOCK_AGENT_XRAY_BIN RELAYDOCK_AGENT_STATS_LISTEN
  export RELAYDOCK_COLOCATED COLOCATED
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
  after_deps="network-online.target"
  wants_deps="network-online.target"
  if [ "${COLOCATED}" = "1" ]; then
    after_deps="network-online.target relaydock.service"
    wants_deps="network-online.target relaydock.service"
  fi
  cat > "${UNIT_FILE}" <<EOF
[Unit]
Description=RelayDock Agent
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
}

write_env_if_missing() {
  if [ -f "${ENV_FILE}" ]; then
    echo "Keeping existing ${ENV_FILE}"
    return 0
  fi
  AGENT_SERVER="${RELAYDOCK_AGENT_SERVER:-}"
  if [ -z "${AGENT_SERVER}" ] && [ "${COLOCATED}" = "1" ]; then
    AGENT_SERVER="${LOCAL_API_URL}"
    echo "Colocated mode: RELAYDOCK_AGENT_SERVER defaulting to ${AGENT_SERVER}"
  fi
  AGENT_NODE_ID="${RELAYDOCK_AGENT_NODE_ID:-}"
  AGENT_TOKEN="${RELAYDOCK_AGENT_TOKEN:-}"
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
    echo "RELAYDOCK_AGENT_ADAPTER=${RELAYDOCK_AGENT_ADAPTER:-sing-box}"
    echo "RELAYDOCK_AGENT_SINGBOX_BIN=${RELAYDOCK_AGENT_SINGBOX_BIN:-sing-box}"
    echo "RELAYDOCK_AGENT_XRAY_BIN=${RELAYDOCK_AGENT_XRAY_BIN:-xray}"
    echo "RELAYDOCK_AGENT_STATS_LISTEN=${RELAYDOCK_AGENT_STATS_LISTEN-}"
  } > "${ENV_FILE}"
  chmod 0600 "${ENV_FILE}"
  chown root:root "${ENV_FILE}"
  echo "Wrote ${ENV_FILE} (adapter=${RELAYDOCK_AGENT_ADAPTER:-sing-box})"
}

install_binary() {
  ASSET="${BINARY_NAME}-${OS}-${ARCH}"
  DOWNLOAD_URL="${PACKAGE_BASE}/${ASSET}"

  TMP_FILE="$(mktemp "${TMPDIR:-/tmp}/relaydock-agent.XXXXXX")"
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
    echo "systemd not found; start the agent manually." >&2
    return 0
  fi
  systemctl daemon-reload
  systemctl enable relaydock-agent >/dev/null
  if [ "${RELAYDOCK_SKIP_START:-0}" = "1" ]; then
    echo "Skipped start (RELAYDOCK_SKIP_START=1)."
    return 0
  fi
  systemctl restart relaydock-agent
  sleep 1
  if systemctl is-active --quiet relaydock-agent; then
    echo "Agent is active."
  else
    echo "Agent failed to start. Recent logs:" >&2
    journalctl -u relaydock-agent -n 40 --no-pager >&2 || true
    exit 1
  fi
  echo "日常管理: sudo relaydock"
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
  managed="${RELAYDOCK_AGENT_PROXY_MANAGED:-}"
  if [ -z "${managed}" ] && [ -f "${ENV_FILE}" ]; then
    managed="$(awk -F= '/^RELAYDOCK_AGENT_PROXY_MANAGED=/{print $2; exit}' "${ENV_FILE}" || true)"
  fi
  case "${managed}" in
    true|TRUE|1|yes|YES) ;;
    *) return 0 ;;
  esac

  adapter="$(resolve_adapter)"
  if [ "${adapter}" = "xray" ]; then
    ensure_xray
  else
    ensure_singbox
  fi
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
  ver="$(curl -fsSL https://api.github.com/repos/SagerNet/sing-box/releases/latest | sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)"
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
  ver="$(curl -fsSL https://api.github.com/repos/XTLS/Xray-core/releases/latest | sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)"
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

main() {
  parse_args "$@"
  need_root
  detect_arch
  ensure_user
  ensure_dirs
  write_env_if_missing
  write_unit
  ensure_proxy_binary
  install_binary
  install_ctl
  start_service
  echo "Done. Adapter=$(resolve_adapter). Check node status in the admin console."
}

main "$@"
