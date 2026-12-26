#!/bin/sh
set -eu

REPO="${RELAYDOCK_REPO:-ShunziMe/relaydock}"
VERSION="${RELAYDOCK_TUNNEL_VERSION:-latest}"
INSTALL_DIR="${RELAYDOCK_INSTALL_DIR:-${HOME}/.local/bin}"
BINARY_NAME="rd-tunnel"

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

download() {
  source_url="$1"
  target_file="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --retry 3 --connect-timeout 15 "${source_url}" -o "${target_file}"
  elif command -v wget >/dev/null 2>&1; then
    wget -q --timeout=15 --tries=3 -O "${target_file}" "${source_url}"
  else
    return 1
  fi
}

release_url() {
  asset_name="$1"
  if [ "${VERSION}" = "latest" ]; then
    printf 'https://github.com/%s/releases/latest/download/%s\n' "${REPO}" "${asset_name}"
  else
    printf 'https://github.com/%s/releases/download/%s/%s\n' "${REPO}" "${VERSION}" "${asset_name}"
  fi
}

install_from_go() {
  mkdir -p "${INSTALL_DIR}"
  echo "Prebuilt release was not available; installing from Go source."
  if ! GOBIN="${INSTALL_DIR}" go install "github.com/${REPO}/cmd/${BINARY_NAME}@${VERSION}"; then
    return 1
  fi
  if [ ! -x "${INSTALL_DIR}/${BINARY_NAME}" ]; then
    echo "go install completed without creating ${INSTALL_DIR}/${BINARY_NAME}" >&2
    return 1
  fi
  echo "Installed ${BINARY_NAME} to ${INSTALL_DIR}/${BINARY_NAME}"
}

DOWNLOAD_URL="$(release_url "${ASSET}")"
if ! download "${DOWNLOAD_URL}" "${TMP_FILE}"; then
  if command -v go >/dev/null 2>&1; then
    if install_from_go; then
      exit 0
    fi
  fi
  echo "Unable to download ${BINARY_NAME}" >&2
  echo "Install Go 1.26+ or download a release binary manually:" >&2
  echo "https://github.com/${REPO}/releases/latest" >&2
  exit 1
fi

if download "${DOWNLOAD_URL}.sha256" "${CHECKSUM_FILE}"; then
  EXPECTED_HASH="$(awk 'NR == 1 { print $1 }' "${CHECKSUM_FILE}")"
  if command -v sha256sum >/dev/null 2>&1; then
    ACTUAL_HASH="$(sha256sum "${TMP_FILE}" | awk '{ print $1 }')"
  elif command -v shasum >/dev/null 2>&1; then
    ACTUAL_HASH="$(shasum -a 256 "${TMP_FILE}" | awk '{ print $1 }')"
  else
    ACTUAL_HASH=""
  fi
  if [ -n "${EXPECTED_HASH}" ] && [ -n "${ACTUAL_HASH}" ] &&
    [ "${EXPECTED_HASH}" != "${ACTUAL_HASH}" ]; then
    echo "Checksum verification failed for ${ASSET}" >&2
    exit 1
  fi
else
  echo "Checksum file was not available; continuing without verification." >&2
fi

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
