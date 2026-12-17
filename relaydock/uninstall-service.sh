#!/bin/sh
# Uninstall RelayDock Service.
#   curl -fsSL https://panel.example.com/install/uninstall-service.sh | sudo bash
# Optional:
#   RELAYDOCK_PURGE=1   also delete data/env/backups
set -eu

need_root() {
  if [ "$(id -u)" -ne 0 ]; then
    echo "Run as root (sudo)." >&2
    exit 1
  fi
}

PREFIX="${RELAYDOCK_PREFIX:-/opt/relaydock}"
ENV_DIR="${RELAYDOCK_ENV_DIR:-/etc/relaydock}"
ENV_FILE="${ENV_DIR}/service.env"
UNIT_FILE="/etc/systemd/system/relaydock.service"
PURGE="${RELAYDOCK_PURGE:-0}"

need_root

echo "==> Stopping relaydock.service"
if command -v systemctl >/dev/null 2>&1; then
  systemctl stop relaydock 2>/dev/null || true
  systemctl disable relaydock 2>/dev/null || true
fi

if [ -f "${UNIT_FILE}" ]; then
  rm -f "${UNIT_FILE}"
  systemctl daemon-reload 2>/dev/null || true
  echo "Removed ${UNIT_FILE}"
fi

if [ -x "${PREFIX}/bin/relaydock-service" ]; then
  rm -f "${PREFIX}/bin/relaydock-service"
  echo "Removed ${PREFIX}/bin/relaydock-service"
fi

if [ "${PURGE}" = "1" ]; then
  echo "==> Purging data (RELAYDOCK_PURGE=1)"
  rm -rf "${PREFIX}"
  rm -f "${ENV_FILE}"
  # Keep agent.env if present.
  if [ -d "${ENV_DIR}" ] && [ ! -f "${ENV_DIR}/agent.env" ]; then
    rmdir "${ENV_DIR}" 2>/dev/null || true
  fi
  echo "Purged ${PREFIX} and ${ENV_FILE}"
else
  echo "Kept data/env. To delete everything: RELAYDOCK_PURGE=1"
fi

echo "Service uninstall finished."
