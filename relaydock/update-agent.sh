#!/bin/sh
# Update relaydock-agent binary in place (keeps /etc/relaydock/agent.env).
#   curl -fsSL https://panel.example.com/install/update-agent.sh | sudo bash
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname "$0")" 2>/dev/null && pwd || true)"
SCRIPT_BASE="${RELAYDOCK_SCRIPT_BASE:-https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock}"

run_installer() {
  if [ -n "${SCRIPT_DIR}" ] && [ -f "${SCRIPT_DIR}/agent.sh" ]; then
    sh "${SCRIPT_DIR}/agent.sh"
    return
  fi
  if [ -n "${SCRIPT_DIR}" ] && [ -f "${SCRIPT_DIR}/install-agent.sh" ]; then
    sh "${SCRIPT_DIR}/install-agent.sh"
    return
  fi
  curl -fsSL "${SCRIPT_BASE}/install-agent.sh" | sh
}

if [ ! -f /etc/relaydock/agent.env ]; then
  echo "No /etc/relaydock/agent.env found. Use the node one-click install command first." >&2
  exit 1
fi

echo "==> Updating RelayDock Agent (env preserved)"
# shellcheck disable=SC1091
set -a
# Export existing env so installer skips prompting and keeps values via file.
# install script keeps existing env file as-is.
set +a
run_installer
echo "Agent update finished."
