#!/usr/bin/env bash
set -euo pipefail
HOME_DIR="${HOME:-/home/shunzi}"
MARKER="# >>> relaydock go toolchain >>>"
PROFILE="${HOME_DIR}/.profile"
touch "${PROFILE}"
if ! grep -Fq "${MARKER}" "${PROFILE}"; then
  cat >> "${PROFILE}" <<EOF

${MARKER}
export PATH="\$HOME/.local/toolchains/go/bin:\$HOME/.local/bin:\$PATH"
# <<< relaydock go toolchain <<<
EOF
  echo "Updated ${PROFILE}"
else
  echo "Already in ${PROFILE}"
fi

# Verify with a fresh login shell
bash -l -c 'go version; which go; go env GOROOT GOPROXY GOSUMDB'
