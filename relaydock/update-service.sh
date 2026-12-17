#!/bin/sh
# Update relaydock-service binary in place (keeps /etc/relaydock/service.env).
#   curl -fsSL https://panel.example.com/install/update-service.sh | sudo bash
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname "$0")" 2>/dev/null && pwd || true)"
SCRIPT_BASE="${RELAYDOCK_SCRIPT_BASE:-https://raw.githubusercontent.com/ShunziMe/SsScripts/main/relaydock}"

run_installer() {
  if [ -n "${SCRIPT_DIR}" ] && [ -f "${SCRIPT_DIR}/service.sh" ]; then
    sh "${SCRIPT_DIR}/service.sh"
    return
  fi
  if [ -n "${SCRIPT_DIR}" ] && [ -f "${SCRIPT_DIR}/install-service.sh" ]; then
    sh "${SCRIPT_DIR}/install-service.sh"
    return
  fi
  curl -fsSL "${SCRIPT_BASE}/install-service.sh" | sh
}

echo "==> Updating RelayDock Service (env preserved)"
run_installer
echo "Service update finished."
