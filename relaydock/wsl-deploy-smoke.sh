#!/usr/bin/env bash
set -eu

DEPLOY="${RELAYDOCK_WSL_DEPLOY_DIR:-/tmp/relaydock-wsl-deploy}"
export PATH="${HOME}/.local/toolchains/go/bin:${PATH}"

mkdir -p "${DEPLOY}/data"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"

go build -o "${DEPLOY}/relaydock-service" ./cmd/relaydock-service

if [[ -f "${DEPLOY}/service.pid" ]]; then
  old_pid="$(cat "${DEPLOY}/service.pid")"
  if kill -0 "${old_pid}" 2>/dev/null; then
    kill "${old_pid}" || true
    sleep 1
  fi
fi

: >"${DEPLOY}/service.log"

export RELAYDOCK_LISTEN=127.0.0.1:18080
export RELAYDOCK_DATA_DIR="${DEPLOY}/data"
export RELAYDOCK_DB_DRIVER=sqlite
export RELAYDOCK_PUBLIC_URL=http://127.0.0.1:18080
export RELAYDOCK_SECURE_COOKIES=false
export RELAYDOCK_ADMIN_USERNAME=admin
export RELAYDOCK_ADMIN_PASSWORD="WslDeploy-Admin1!"
export RELAYDOCK_ADMIN_PATH=/console-wsl
export RELAYDOCK_PAYMENT_PROVIDER=mock
export RELAYDOCK_PAYMENT_MODE=test

nohup "${DEPLOY}/relaydock-service" >>"${DEPLOY}/service.log" 2>&1 &
echo $! >"${DEPLOY}/service.pid"
echo "started pid $(cat "${DEPLOY}/service.pid")"

for i in $(seq 1 30); do
  if curl -sf "http://127.0.0.1:18080/api/health" >/dev/null 2>&1; then
    echo "healthy after ${i}s"
    exit 0
  fi
  sleep 1
done

echo "health check failed; last log lines:"
tail -50 "${DEPLOY}/service.log"
exit 1