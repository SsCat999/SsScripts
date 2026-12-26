#!/bin/sh
# Update both Service and Agent on the same VPS.
#   curl -fsSL https://panel.example.com/install/update-colocated.sh | sudo bash
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname "$0")" 2>/dev/null && pwd || true)"
if [ -z "${RELAYDOCK_SCRIPT_BASE:-}" ]; then
  if [ -n "${RELAYDOCK_PANEL_URL:-}" ]; then
    RELAYDOCK_SCRIPT_BASE="${RELAYDOCK_PANEL_URL%/}/install"
  else
    RELAYDOCK_SCRIPT_BASE="https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock"
  fi
fi
SCRIPT_BASE="${RELAYDOCK_SCRIPT_BASE}"

run_one() {
  name="$1"
  if [ -n "${SCRIPT_DIR}" ] && [ -f "${SCRIPT_DIR}/${name}" ]; then
    sh "${SCRIPT_DIR}/${name}"
    return
  fi
  curl -fsSL "${SCRIPT_BASE}/${name}" | sh
}

echo "==> [1/2] Updating Service"
run_one update-service.sh

if [ -f /etc/relaydock/agent.env ]; then
  echo "==> [2/2] Updating Agent"
  run_one update-agent.sh
else
  echo "==> [2/2] Skip Agent (no /etc/relaydock/agent.env)"
fi

echo "Colocated update finished."
