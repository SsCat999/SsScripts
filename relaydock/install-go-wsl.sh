#!/usr/bin/env bash
set -euo pipefail

GO_VERSION="1.26.0"
GO_TGZ="go${GO_VERSION}.linux-amd64.tar.gz"
HOME_DIR="${HOME:-/home/shunzi}"
INSTALL_ROOT="${HOME_DIR}/.local/toolchains"
INSTALL_DIR="${INSTALL_ROOT}/go"
MARKER="# >>> relaydock go toolchain >>>"
TMP_FILE="/tmp/${GO_TGZ}"

URLS=(
  "https://mirrors.aliyun.com/golang/${GO_TGZ}"
  "https://mirrors.ustc.edu.cn/golang/${GO_TGZ}"
  "https://golang.google.cn/dl/${GO_TGZ}"
  "https://go.dev/dl/${GO_TGZ}"
)

echo "user=$(id -un) home=${HOME_DIR} arch=$(uname -m)"
export HOME="${HOME_DIR}"

sudo DEBIAN_FRONTEND=noninteractive apt-get install -y curl ca-certificates git >/dev/null

mkdir -p "${INSTALL_ROOT}" "${HOME_DIR}/.local/bin" /tmp
rm -f "${TMP_FILE}"

downloaded=0
for url in "${URLS[@]}"; do
  echo "Trying ${url}"
  if curl -fL --connect-timeout 15 --max-time 300 --retry 2 --retry-delay 2 -o "${TMP_FILE}" "${url}"; then
    if [[ -s "${TMP_FILE}" ]]; then
      echo "Downloaded from ${url}"
      ls -lh "${TMP_FILE}"
      downloaded=1
      break
    fi
  fi
  echo "Failed: ${url}"
  rm -f "${TMP_FILE}"
done

if [[ "${downloaded}" -ne 1 ]]; then
  echo "ERROR: all download mirrors failed" >&2
  exit 1
fi

# basic sanity: gzip/tar header
if ! tar -tzf "${TMP_FILE}" >/dev/null 2>&1; then
  echo "ERROR: downloaded file is not a valid tar.gz" >&2
  exit 1
fi

rm -rf "${INSTALL_DIR}"
tar -C "${INSTALL_ROOT}" -xzf "${TMP_FILE}"
rm -f "${TMP_FILE}"

if [[ ! -x "${INSTALL_DIR}/bin/go" ]]; then
  echo "ERROR: go binary missing after extract" >&2
  exit 1
fi

BASHRC="${HOME_DIR}/.bashrc"
touch "${BASHRC}"
if ! grep -Fq "${MARKER}" "${BASHRC}"; then
  cat >> "${BASHRC}" <<EOF

${MARKER}
export PATH="\$HOME/.local/toolchains/go/bin:\$HOME/.local/bin:\$PATH"
# <<< relaydock go toolchain <<<
EOF
  echo "Updated ${BASHRC}"
else
  echo "PATH already configured in ${BASHRC}"
fi

export PATH="${INSTALL_DIR}/bin:${HOME_DIR}/.local/bin:${PATH:-}"
hash -r
go version
go env -w GOPROXY=https://goproxy.cn,direct
go env -w GOSUMDB=sum.golang.google.cn

echo "---- go env ----"
go env GOROOT GOPATH GOPROXY GOSUMDB GOTOOLCHAIN
which go
echo "OK: Go ${GO_VERSION} installed at ${INSTALL_DIR}"
