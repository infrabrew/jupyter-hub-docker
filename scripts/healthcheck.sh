#!/usr/bin/env bash
# Smoke tests for the deployed JupyterHub container (Ubuntu or RHEL flavor).
set -uo pipefail
cd "$(dirname "$0")/.."
# Pick up CONTAINER_NAME / HOST_PORT from .env so this works for whichever
# flavor is deployed (e.g. jupyterhub-ad-rhel on a different port).
[ -f .env ] && set -a && . ./.env && set +a
C="${CONTAINER_NAME:-jupyterhub-ad}"
PORT="${HOST_PORT:-8001}"

echo "== compose ps =="
sudo docker compose ps
echo
echo "== hub api (http://localhost:${PORT}/hub/api) =="
curl -fsS "http://localhost:${PORT}/hub/api" && echo
echo
echo "== AD user resolution via SSSD passthrough =="
sudo docker exec "$C" getent passwd coreai
sudo docker exec "$C" id coreai
echo
echo "== GPU =="
sudo docker exec "$C" nvidia-smi -L
sudo docker exec "$C" /opt/conda/envs/ai/bin/python -c \
  "import torch; print('torch', torch.__version__, '| cuda', torch.cuda.is_available(), '|', torch.cuda.get_device_name(0) if torch.cuda.is_available() else 'no-gpu')"
echo
echo "== kernels =="
sudo docker exec "$C" /opt/conda/bin/jupyter kernelspec list
echo
echo "== /home (AD-linked storage; = host /nhdfs) =="
sudo docker exec "$C" ls -la /home
