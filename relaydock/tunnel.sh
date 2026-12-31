#!/bin/sh
# Detect the local Unix system, then run the matching rd-tunnel installer.
# Windows and Unix installers are separate files so quoting and charset stay native.
#
# Panel-hosted:
#   curl -fsSL https://panel.example.com/install/tunnel | sh
# Start in background after install:
#   curl -fsSL https://panel.example.com/install/tunnel | sh -s -- --client-token TOKEN --client-id 1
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

RELAYDOCK_PANEL_URL="$(unwrap_value "${RELAYDOCK_PANEL_URL:-}")"
RELAYDOCK_SCRIPT_BASE="$(unwrap_value "${RELAYDOCK_SCRIPT_BASE:-}")"
export RELAYDOCK_PANEL_URL RELAYDOCK_SCRIPT_BASE

uname_s="$(uname -s 2>/dev/null || true)"
case "${uname_s}" in
  Linux)
    script_name="tunnel-linux.sh"
    public_script_name="install-rd-tunnel-linux.sh"
    ;;
  Darwin)
    script_name="tunnel-darwin.sh"
    public_script_name="install-rd-tunnel-darwin.sh"
    ;;
  *)
    echo "Unsupported operating system: ${uname_s:-unknown}" >&2
    echo "On Windows, run the PowerShell installer instead of this shell script." >&2
    exit 1
    ;;
esac

script_base="${RELAYDOCK_SCRIPT_BASE:-}"
if [ -z "${script_base}" ] && [ -n "${RELAYDOCK_PANEL_URL:-}" ]; then
  script_base="${RELAYDOCK_PANEL_URL%/}/install"
fi
if [ -z "${script_base}" ]; then
  script_base="https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock"
  script_name="${public_script_name}"
fi

script_url="${script_base%/}/${script_name}"
echo "Detected ${uname_s}; running ${script_name}"

tmp_file="$(mktemp "${TMPDIR:-/tmp}/rd-tunnel-install.XXXXXX")"
cleanup_detector() {
  rm -f "${tmp_file}"
}
trap cleanup_detector EXIT INT TERM

if command -v curl >/dev/null 2>&1; then
  curl -fsSL --retry 3 --connect-timeout 15 "${script_url}" -o "${tmp_file}"
elif command -v wget >/dev/null 2>&1; then
  wget -q --timeout=15 --tries=3 -O "${tmp_file}" "${script_url}"
else
  echo "curl or wget is required to download ${script_name}" >&2
  exit 1
fi

if [ ! -s "${tmp_file}" ]; then
  echo "Downloaded installer was empty: ${script_url}" >&2
  exit 1
fi

sh "${tmp_file}" "$@"
