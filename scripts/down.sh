#!/usr/bin/env bash
# Stop and remove the JupyterHub container (state/ is preserved).
set -euo pipefail
cd "$(dirname "$0")/.."
sudo docker compose down "$@"
