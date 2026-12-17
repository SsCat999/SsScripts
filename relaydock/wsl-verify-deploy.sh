#!/usr/bin/env bash
set -eu

BASE="${RELAYDOCK_WSL_BASE:-http://127.0.0.1:18080}"
ADMIN_PATH="/console-wsl"
ADMIN_PASS="${RELAYDOCK_ADMIN_PASSWORD:-WslDeploy-Admin1!}"
COOKIE_JAR="/tmp/relaydock-wsl-cookies.txt"

echo "=== GET /api/health ==="
curl -sS "${BASE}/api/health"
echo ""

echo "=== GET ${ADMIN_PATH}/ (admin UI shell) ==="
code=$(curl -sS -o /dev/null -w "%{http_code}" "${BASE}${ADMIN_PATH}/")
echo "HTTP ${code}"

echo "=== POST admin login ==="
login_body=$(curl -sS -c "${COOKIE_JAR}" -b "${COOKIE_JAR}" \
  -H "Content-Type: application/json" \
  -X POST "${BASE}/api/v1/auth/login" \
  -d "{\"username\":\"admin\",\"password\":\"${ADMIN_PASS}\"}")
echo "${login_body}" | head -c 500
echo ""

csrf=$(printf '%s' "${login_body}" | python3 -c 'import json,sys; d=json.load(sys.stdin); print((d.get("data") or {}).get("csrf_token",""))')

if [[ -z "${csrf}" ]]; then
  echo "WARN: no csrf_token in login response"
  exit 0
fi

echo "=== GET payments config (mock ready?) ==="
curl -sS -b "${COOKIE_JAR}" \
  -H "X-CSRF-Token: ${csrf}" \
  "${BASE}/api/v1/admin/payments/config" | head -c 400
echo ""

echo "=== GET admin overview ==="
curl -sS -b "${COOKIE_JAR}" \
  -H "X-CSRF-Token: ${csrf}" \
  "${BASE}/api/v1/admin/overview" | head -c 400
echo ""