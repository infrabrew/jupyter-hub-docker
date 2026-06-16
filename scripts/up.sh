#!/usr/bin/env bash
# Start (or recreate) the JupyterHub container.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p state
sudo docker compose up -d "$@"
sudo docker compose ps
