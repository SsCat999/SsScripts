#!/bin/sh
# Install rd-tunnel (RelayDock reverse-tunnel client).
#
# Panel-hosted:
#   curl -fsSL https://panel.example.com/install/tunnel.sh | sh
# Optional:
#   RELAYDOCK_VERSION=v0.1.21
#   RELAYDOCK_PACKAGE_BASE=https://raw.githubusercontent.com/SsCat999/SsScripts/main/packages/v0.1.21
#   RELAYDOCK_INSTALL_DIR=$HOME/.local/bin
#   RELAYDOCK_SKIP_CHECKSUM=1
set -eu

# Prebuilt packages are published to the public SsScripts package mirror.
REPO="${RELAYDOCK_REPO:-SsCat999/SsScripts}"
VERSION="${RELAYDOCK_VERSION:-${RELAYDOCK_TUNNEL_VERSION:-v0.1.21}}"
INSTALL_DIR="${RELAYDOCK_INSTALL_DIR:-${HOME}/.local/bin}"
BINARY_NAME="rd-tunnel"
PACKAGE_BASE="${RELAYDOCK_PACKAGE_BASE:-https://raw.githubusercontent.com/${REPO}/main/packages/${VERSION}}"

case "$(uname -s)" in
  Linux) OS="linux" ;;
  Darwin) OS="darwin" ;;
  *)
    echo "Unsupported operating system: $(uname -s)" >&2
    echo "Use the Windows PowerShell installer on Windows." >&2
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

ASSET="rd-tunnel-${OS}-${ARCH}"
TMP_FILE="$(mktemp "${TMPDIR:-/tmp}/${BINARY_NAME}.XXXXXX")"
CHECKSUM_FILE="${TMP_FILE}.sha256"
trap 'rm -f "${TMP_FILE}" "${CHECKSUM_FILE}"' EXIT INT TERM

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
