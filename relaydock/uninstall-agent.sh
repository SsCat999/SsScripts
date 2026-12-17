#!/bin/sh
# Uninstall RelayDock Agent (does not remove sing-box by default).
#   curl -fsSL https://panel.example.com/install/uninstall-agent.sh | sudo bash
# Optional:
#   RELAYDOCK_PURGE=1              also delete agent data/env
#   RELAYDOCK_REMOVE_SINGBOX=1     also remove /usr/local/bin/sing-box
set -eu

need_root() {
  if [ "$(id -u)" -ne 0 ]; then
    echo "Run as root (sudo)." >&2
    exit 1
  fi
}

PREFIX="${RELAYDOCK_AGENT_PREFIX:-/opt/relaydock-agent}"
ENV_DIR="${RELAYDOCK_ENV_DIR:-/etc/relaydock}"
ENV_FILE="${ENV_DIR}/agent.env"
UNIT_FILE="/etc/systemd/system/relaydock-agent.service"
PURGE="${RELAYDOCK_PURGE:-0}"
REMOVE_SINGBOX="${RELAYDOCK_REMOVE_SINGBOX:-0}"

need_root

echo "==> Stopping relaydock-agent.service"
if command -v systemctl >/dev/null 2>&1; then
  systemctl stop relaydock-agent 2>/dev/null || true
  systemctl disable relaydock-agent 2>/dev/null || true
fi

if [ -f "${UNIT_FILE}" ]; then
  rm -f "${UNIT_FILE}"
  systemctl daemon-reload 2>/dev/null || true
  echo "Removed ${UNIT_FILE}"
fi

if [ -x "${PREFIX}/bin/relaydock-agent" ]; then
  rm -f "${PREFIX}/bin/relaydock-agent"
  echo "Removed ${PREFIX}/bin/relaydock-agent"
fi

# Best-effort stop of managed proxy children.
pkill -f '/opt/relaydock-agent/.*/sing-box' 2>/dev/null || true
pkill -f '/opt/relaydock-agent/.*/xray' 2>/dev/null || true

if [ "${REMOVE_SINGBOX}" = "1" ] && [ -x /usr/local/bin/sing-box ]; then
  rm -f /usr/local/bin/sing-box
  echo "Removed /usr/local/bin/sing-box"
fi

if [ "${PURGE}" = "1" ]; then
  echo "==> Purging agent data (RELAYDOCK_PURGE=1)"
  rm -rf "${PREFIX}"
  rm -f "${ENV_FILE}"
  if [ -d "${ENV_DIR}" ] && [ ! -f "${ENV_DIR}/service.env" ]; then
    rmdir "${ENV_DIR}" 2>/dev/null || true
  fi
  echo "Purged ${PREFIX} and ${ENV_FILE}"
else
  echo "Kept data/env. To delete everything: RELAYDOCK_PURGE=1"
fi

echo "Agent uninstall finished."
