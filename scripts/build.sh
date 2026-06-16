#!/usr/bin/env bash
# Build the JupyterHub image (long: pulls PyTorch cu128 + full AI stack).
set -euo pipefail
cd "$(dirname "$0")/.."
sudo docker compose build "$@"
