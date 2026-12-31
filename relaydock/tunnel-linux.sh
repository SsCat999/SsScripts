#!/bin/sh
# Install rd-tunnel on Linux, including WSL.
#
# Panel-hosted:
#   curl -fsSL https://panel.example.com/install/tunnel-linux.sh | sh
# Start in background after install:
#   curl -fsSL https://panel.example.com/install/tunnel-linux.sh | sh -s -- --client-token TOKEN --client-id 1
# Optional:
#   RELAYDOCK_VERSION=v0.1.25
#   RELAYDOCK_PACKAGE_BASE=https://raw.githubusercontent.com/SsCat999/SsScripts/main/packages/v0.1.25
#   RELAYDOCK_INSTALL_DIR=$HOME/.local/bin
#   RELAYDOCK_SKIP_CHECKSUM=1
#   RELAYDOCK_FORCE_DOWNLOAD=1
set -eu


unwrap_value() {
  value="$1"
  case "${value}" in
    \'*\')
      value="${value#\'}"
      value="${value%\'}"
      ;;
    \"*\")
      value="${value#\"}"
      value="${value%\"}"
      ;;
  esac
  printf '%s' "${value}"
}

SERVER="$(unwrap_value "${RELAYDOCK_PANEL_URL:-}")"
CLIENT_TOKEN="$(unwrap_value "${RELAYDOCK_CLIENT_TOKEN:-}")"
CLIENT_ID="$(unwrap_value "${RELAYDOCK_CLIENT_ID:-}")"
RELAY_ID="$(unwrap_value "${RELAYDOCK_RELAY_ID:-}")"
TOKEN="$(unwrap_value "${RELAYDOCK_TOKEN:-}")"
TARGET="$(unwrap_value "${RELAYDOCK_TARGET:-}")"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --server)
      SERVER="$(unwrap_value "${2:-}")"
      shift 2
      ;;
    --client-token)
      CLIENT_TOKEN="$(unwrap_value "${2:-}")"
      shift 2
      ;;
    --client-id)
      CLIENT_ID="$(unwrap_value "${2:-}")"
      shift 2
      ;;
    --relay-id)
      RELAY_ID="$(unwrap_value "${2:-}")"
      shift 2
      ;;
    --token)
      TOKEN="$(unwrap_value "${2:-}")"
      shift 2
      ;;
    --target)
      TARGET="$(unwrap_value "${2:-}")"
      shift 2
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

# Prebuilt packages are published to the public SsScripts package mirror.
REPO="${RELAYDOCK_REPO:-SsCat999/SsScripts}"
VERSION="${RELAYDOCK_VERSION:-${RELAYDOCK_TUNNEL_VERSION:-v0.1.25}}"
INSTALL_DIR="${RELAYDOCK_INSTALL_DIR:-${HOME}/.local/bin}"
BINARY_NAME="rd-tunnel"
PACKAGE_BASE="${RELAYDOCK_PACKAGE_BASE:-https://raw.githubusercontent.com/${REPO}/main/packages/${VERSION}}"

if [ "$(uname -s)" != "Linux" ]; then
  echo "This installer is for Linux. Detected: $(uname -s)" >&2
  exit 1
fi
OS="linux"

case "$(uname -m)" in
  x86_64|amd64) ARCH="amd64" ;;
  aarch64|arm64) ARCH="arm64" ;;
  *)
    echo "Unsupported CPU architecture: $(uname -m)" >&2
    exit 1
    ;;
esac

ASSET="rd-tunnel-${OS}-${ARCH}"
TMP_FILE=""
CHECKSUM_FILE=""
BINARY_PATH=""
cleanup_download() {
  if [ -n "${TMP_FILE}" ]; then
    rm -f "${TMP_FILE}"
  fi
  if [ -n "${CHECKSUM_FILE}" ]; then
    rm -f "${CHECKSUM_FILE}"
  fi
}
trap cleanup_download EXIT INT TERM

is_github_url() {
  case "$1" in
    *github.com/*|*githubusercontent.com/*|*jsdelivr.net/*) return 0 ;;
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
      curl -fsSL --noproxy '*' --retry 2 --connect-timeout 8 "${source_url}" -o "${target_file}"
    elif [ -n "${proxy_url}" ]; then
      curl -fsSL --proxy "${proxy_url}" --retry 2 --connect-timeout 6 "${source_url}" -o "${target_file}"
    else
      curl -fsSL --retry 3 --connect-timeout 15 "${source_url}" -o "${target_file}"
    fi
  elif command -v wget >/dev/null 2>&1; then
    if [ "${direct}" = "1" ]; then
      wget -q --no-proxy --timeout=8 --tries=2 -O "${target_file}" "${source_url}"
    elif [ -n "${proxy_url}" ]; then
      https_proxy="${proxy_url}" http_proxy="${proxy_url}" all_proxy="${proxy_url}" \
        wget -q --timeout=8 --tries=2 -O "${target_file}" "${source_url}"
    else
      wget -q --timeout=15 --tries=3 -O "${target_file}" "${source_url}"
    fi
  else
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

verify_checksum() {
  asset_url="$1"
  if [ "${RELAYDOCK_SKIP_CHECKSUM:-0}" = "1" ]; then
    echo "Checksum verification skipped (RELAYDOCK_SKIP_CHECKSUM=1)."
    return 0
  fi
  if ! download "${asset_url}.sha256" "${CHECKSUM_FILE}"; then
    echo "Checksum file was not available; continuing without verification." >&2
    return 0
  fi
  EXPECTED_HASH="$(awk 'NR == 1 { print $1 }' "${CHECKSUM_FILE}")"
  if command -v sha256sum >/dev/null 2>&1; then
    ACTUAL_HASH="$(sha256sum "${TMP_FILE}" | awk '{ print $1 }')"
  elif command -v shasum >/dev/null 2>&1; then
    ACTUAL_HASH="$(shasum -a 256 "${TMP_FILE}" | awk '{ print $1 }')"
  else
    echo "No sha256 tool found; continuing without verification." >&2
    return 0
  fi
  if [ -n "${EXPECTED_HASH}" ] && [ -n "${ACTUAL_HASH}" ] &&
    [ "${EXPECTED_HASH}" != "${ACTUAL_HASH}" ]; then
    echo "Checksum verification failed for ${ASSET}" >&2
    return 1
  fi
}

finish_install() {
  mkdir -p "${INSTALL_DIR}"
  cp "${TMP_FILE}" "${INSTALL_DIR}/${BINARY_NAME}"
  chmod 0755 "${INSTALL_DIR}/${BINARY_NAME}"
  echo "Installed ${BINARY_NAME} to ${INSTALL_DIR}/${BINARY_NAME}"
  case ":${PATH}:" in
    *":${INSTALL_DIR}:"*) ;;
    *)
      echo "Add ${INSTALL_DIR} to PATH before running ${BINARY_NAME}:"
      echo "  export PATH=\"${INSTALL_DIR}:\$PATH\""
      ;;
  esac
}

resolve_existing_binary() {
  if [ -x "${INSTALL_DIR}/${BINARY_NAME}" ]; then
    BINARY_PATH="${INSTALL_DIR}/${BINARY_NAME}"
    return 0
  fi
  if command -v "${BINARY_NAME}" >/dev/null 2>&1; then
    BINARY_PATH="$(command -v "${BINARY_NAME}")"
    return 0
  fi
  return 1
}

download_and_install() {
  TMP_FILE="$(mktemp "${TMPDIR:-/tmp}/${BINARY_NAME}.XXXXXX")"
  CHECKSUM_FILE="${TMP_FILE}.sha256"
  CANDIDATE_URLS=""
  # 1) Caller-provided or default package base (raw.githubusercontent)
  CANDIDATE_URLS="${CANDIDATE_URLS} ${PACKAGE_BASE}/${ASSET}"
  # 2) jsDelivr CDN for the public package mirror (often works when raw GitHub is reset)
  if [ "${REPO}" = "SsCat999/SsScripts" ] && [ -z "${RELAYDOCK_PACKAGE_BASE:-}" ]; then
    CANDIDATE_URLS="${CANDIDATE_URLS} https://cdn.jsdelivr.net/gh/${REPO}@main/packages/${VERSION}/${ASSET}"
  fi

  downloaded=0
  for url in ${CANDIDATE_URLS}; do
    echo "Trying ${url}"
    if download "${url}" "${TMP_FILE}"; then
      if [ ! -s "${TMP_FILE}" ]; then
        echo "Download was empty: ${url}" >&2
        rm -f "${TMP_FILE}"
        continue
      fi
      if ! verify_checksum "${url}"; then
        rm -f "${TMP_FILE}" "${CHECKSUM_FILE}"
        continue
      fi
      downloaded=1
      break
    fi
  done

  if [ "${downloaded}" -ne 1 ]; then
    echo "Unable to download ${BINARY_NAME} (${ASSET})." >&2
    echo "Public packages live under:" >&2
    echo "  https://github.com/${REPO}/tree/main/packages/${VERSION}" >&2
    echo "Workarounds:" >&2
    echo "  1) set RELAYDOCK_VERSION to a package directory that contains ${ASSET}" >&2
    echo "  2) set RELAYDOCK_PACKAGE_BASE to a directory hosting ${ASSET} and ${ASSET}.sha256" >&2
    echo "  3) copy a prebuilt binary into ${INSTALL_DIR}/${BINARY_NAME}" >&2
    exit 1
  fi

  finish_install
  BINARY_PATH="${INSTALL_DIR}/${BINARY_NAME}"
}

state_dir() {
  printf '%s\n' "${HOME}/.local/share/relaydock"
}

instance_key() {
  if [ -n "${CLIENT_ID}" ]; then
    printf 'client-%s\n' "${CLIENT_ID}"
    return
  fi
  if [ -n "${RELAY_ID}" ]; then
    printf 'relay-%s\n' "${RELAY_ID}"
    return
  fi
  printf 'default\n'
}

stop_existing_instance() {
  pid_file="$1"
  if [ ! -f "${pid_file}" ]; then
    return 0
  fi
  old_pid="$(tr -d ' \r\n' < "${pid_file}")"
  if [ -n "${old_pid}" ] && kill -0 "${old_pid}" 2>/dev/null; then
    kill "${old_pid}" 2>/dev/null || true
    sleep 1
    if kill -0 "${old_pid}" 2>/dev/null; then
      kill -9 "${old_pid}" 2>/dev/null || true
    fi
  fi
  rm -f "${pid_file}"
}

start_tunnel() {
  if [ -z "${CLIENT_TOKEN}" ] && { [ -z "${RELAY_ID}" ] || [ -z "${TOKEN}" ] || [ -z "${TARGET}" ]; }; then
    return 0
  fi
  if [ -z "${SERVER}" ]; then
    echo "Missing panel URL. Re-run the command copied from the panel." >&2
    exit 1
  fi
  if [ -z "${BINARY_PATH}" ] || [ ! -x "${BINARY_PATH}" ]; then
    echo "rd-tunnel is not installed." >&2
    exit 1
  fi

  mkdir -p "$(state_dir)"
  pid_file="$(state_dir)/rd-tunnel-$(instance_key).pid"
  log_file="$(state_dir)/rd-tunnel.log"
  stop_existing_instance "${pid_file}"

  set -- --server "${SERVER}"
  if [ -n "${CLIENT_TOKEN}" ]; then
    set -- "$@" --client-token "${CLIENT_TOKEN}"
  else
    set -- "$@" --relay-id "${RELAY_ID}" --token "${TOKEN}" --target "${TARGET}"
  fi

  if "${BINARY_PATH}" --help 2>&1 | grep -Eq -- '(^|[[:space:]])-{1,2}daemon([[:space:]=]|$)'; then
    start_output="$("${BINARY_PATH}" --daemon "$@")"
    echo "${start_output}"
    daemon_pid="$(printf '%s\n' "${start_output}" | sed -n 's/.*pid \([0-9][0-9]*\).*/\1/p' | head -n 1)"
  else
    nohup "${BINARY_PATH}" "$@" >> "${log_file}" 2>&1 &
    daemon_pid="$!"
    echo "rd-tunnel started in background, pid ${daemon_pid}, log ${log_file}"
  fi
  if [ -n "${daemon_pid}" ]; then
    printf '%s\n' "${daemon_pid}" > "${pid_file}"
  fi
}

if [ "${RELAYDOCK_FORCE_DOWNLOAD:-0}" != "1" ] && resolve_existing_binary; then
  echo "Found existing ${BINARY_PATH}; skip download"
else
  download_and_install
fi

start_tunnel
