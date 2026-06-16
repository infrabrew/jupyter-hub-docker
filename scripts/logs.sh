#!/usr/bin/env bash
# Tail JupyterHub logs.
set -euo pipefail
cd "$(dirname "$0")/.."
sudo docker compose logs -f "$@"
