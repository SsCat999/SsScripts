#!/bin/sh
# Uninstall Agent then Service on the same VPS.
#   curl -fsSL https://panel.example.com/install/uninstall-colocated.sh | sudo bash
# Optional: RELAYDOCK_PURGE=1  RELAYDOCK_REMOVE_SINGBOX=1
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname "$0")" 2>/dev/null && pwd || true)"
SCRIPT_BASE="${RELAYDOCK_SCRIPT_BASE:-${SCRIPT_DIR:-https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock}}"

run_one() {
  name="$1"
  if [ -n "${SCRIPT_DIR}" ] && [ -f "${SCRIPT_DIR}/${name}" ]; then
    env RELAYDOCK_PURGE="${RELAYDOCK_PURGE:-0}" \
      RELAYDOCK_REMOVE_SINGBOX="${RELAYDOCK_REMOVE_SINGBOX:-0}" \
      sh "${SCRIPT_DIR}/${name}"
    return
  fi
  curl -fsSL "${SCRIPT_BASE}/${name}" | env \
    RELAYDOCK_PURGE="${RELAYDOCK_PURGE:-0}" \
    RELAYDOCK_REMOVE_SINGBOX="${RELAYDOCK_REMOVE_SINGBOX:-0}" \
    sh
}

echo "==> [1/2] Uninstall Agent"
run_one uninstall-agent.sh

echo "==> [2/2] Uninstall Service"
run_one uninstall-service.sh

echo "Colocated uninstall finished."
