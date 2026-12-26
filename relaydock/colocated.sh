#!/bin/sh
# Install RelayDock Service (+ optional Agent) on the SAME VPS.
#
# Short form:
#   curl -fsSL .../install-colocated.sh | sudo bash -s -- https://panel.example.com
# With agent in one go (after you already have node id/token):
#   ... | sudo bash -s -- https://panel.example.com 1 'TOKEN'
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname "$0")" 2>/dev/null && pwd || true)"
export RELAYDOCK_COLOCATED=1

SCRIPT_BASE="${RELAYDOCK_SCRIPT_BASE:-}"
if [ -z "${SCRIPT_BASE}" ]; then
  if [ -n "${RELAYDOCK_PANEL_URL:-}" ]; then
    SCRIPT_BASE="${RELAYDOCK_PANEL_URL%/}/install"
  else
    SCRIPT_BASE="https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock"
  fi
fi
export RELAYDOCK_SCRIPT_BASE="${SCRIPT_BASE}"

PUBLIC_URL="${1:-${RELAYDOCK_PUBLIC_URL:-}}"
NODE_ID=""
TOKEN=""
case "$#" in
  0|1) ;;
  2)
    # Treat as URL + admin password for service-only install.
    RELAYDOCK_ADMIN_PASSWORD="${2}"
    ;;
  *)
    NODE_ID="${2}"
    TOKEN="${3}"
    ;;
esac

if [ -n "${PUBLIC_URL}" ]; then
  RELAYDOCK_PUBLIC_URL="${PUBLIC_URL}"
fi
if [ -n "${NODE_ID}" ]; then
  RELAYDOCK_AGENT_NODE_ID="${NODE_ID}"
fi
if [ -n "${TOKEN}" ]; then
  RELAYDOCK_AGENT_TOKEN="${TOKEN}"
fi
export RELAYDOCK_PUBLIC_URL RELAYDOCK_ADMIN_PASSWORD RELAYDOCK_AGENT_NODE_ID RELAYDOCK_AGENT_TOKEN

run_script() {
  # run_script <install-name> <panel-alt-name> [args...]
  name="$1"
  alt="$2"
  shift 2
  if [ -n "${SCRIPT_DIR}" ] && [ -f "${SCRIPT_DIR}/${alt}" ]; then
    env RELAYDOCK_COLOCATED=1 sh "${SCRIPT_DIR}/${alt}" "$@"
    return
  fi
  if [ -n "${SCRIPT_DIR}" ] && [ -f "${SCRIPT_DIR}/${name}" ]; then
    env RELAYDOCK_COLOCATED=1 sh "${SCRIPT_DIR}/${name}" "$@"
    return
  fi
  curl -fsSL "${SCRIPT_BASE}/${name}" | env RELAYDOCK_COLOCATED=1 sh -s -- "$@"
}

echo "==> [1/2] Installing RelayDock Service (panel) on this VPS"
if [ -n "${RELAYDOCK_PUBLIC_URL:-}" ] && [ -n "${RELAYDOCK_ADMIN_PASSWORD:-}" ] && [ -z "${RELAYDOCK_AGENT_NODE_ID:-}" ]; then
  run_script install-service.sh service.sh "${RELAYDOCK_PUBLIC_URL}" "${RELAYDOCK_ADMIN_PASSWORD}"
elif [ -n "${RELAYDOCK_PUBLIC_URL:-}" ]; then
  run_script install-service.sh service.sh "${RELAYDOCK_PUBLIC_URL}"
else
  run_script install-service.sh service.sh
fi

if [ -z "${RELAYDOCK_AGENT_NODE_ID:-}" ] || [ -z "${RELAYDOCK_AGENT_TOKEN:-}" ]; then
  cat <<'EOF'

Panel installed (or already present).

Next on THIS same VPS:
  1. Open the admin UI and create a node.
  2. Copy the one-click Agent command from the popup. The same panel URL works on this machine.

EOF
  exit 0
fi

echo "==> [2/2] Installing RelayDock Agent on the same VPS"
run_script install-agent.sh agent.sh local "${RELAYDOCK_AGENT_NODE_ID}" "${RELAYDOCK_AGENT_TOKEN}"

echo "Colocated install done. Check: sudo rdui status"
