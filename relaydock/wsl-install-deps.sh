#!/bin/bash
# Install RelayDock WSL dev dependencies (Node 22, Chromium, Docker).
# Usage: bash scripts/wsl-install-deps.sh

set -eu

if ! command -v sudo >/dev/null; then
  echo "sudo is required" >&2
  exit 1
fi

sudo apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
  ca-certificates curl gnupg chromium-browser docker.io docker-compose-v2

curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y nodejs

sudo usermod -aG docker "${USER}" || true
sudo service docker start 2>/dev/null || sudo systemctl start docker 2>/dev/null || true

echo "Node: $(node --version)"
echo "Chromium: $(command -v chromium-browser || command -v chromium)"
echo "Docker: $(docker --version 2>/dev/null || echo not-running)"
echo "Add CHROME_PATH=/usr/bin/chromium-browser when running ui-smoke.mjs in WSL."