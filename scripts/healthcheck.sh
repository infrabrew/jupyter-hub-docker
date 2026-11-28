#!/usr/bin/env bash
# Smoke tests for the deployed JupyterHub container (Ubuntu, RHEL, or AlmaLinux flavor).
set -uo pipefail
cd "$(dirname "$0")/.."
# Pick up CONTAINER_NAME / HOST_PORT from .env so this works for whichever
# flavor is deployed (e.g. CONTAINER_NAME=jupyterhub-ad-almalinux ./scripts/healthcheck.sh).
_CALLER_C="${CONTAINER_NAME:-}"
_CALLER_PORT="${HOST_PORT:-}"
[ -f .env ] && set -a && . ./.env && set +a
C="${_CALLER_C:-${CONTAINER_NAME:-jupyterhub-ad}}"
PORT="${_CALLER_PORT:-${HOST_PORT:-8001}}"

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
echo "== GPU & AI/ML venv imports =="
sudo docker exec "$C" nvidia-smi -L
sudo docker exec "$C" /opt/venvs/ai/bin/python -c "\
import os, time, warnings, re, math; \
from pathlib import Path; \
import matplotlib.pyplot as plt, numpy as np, pandas as pd; \
from sklearn.ensemble import RandomForestClassifier; \
from sklearn.metrics import accuracy_score; \
from sklearn.model_selection import train_test_split; \
from sklearn.preprocessing import LabelEncoder, StandardScaler; \
import torch, torch.nn as nn, torch.nn.functional as F; \
from torch.utils.data import DataLoader, TensorDataset; \
import streamlit as st, pydeck as pdk; \
print('torch', torch.__version__, '| cuda', torch.cuda.is_available(), '|', torch.cuda.get_device_name(0) if torch.cuda.is_available() else 'no-gpu', '| streamlit', st.__version__, '| pydeck', pdk.__version__)"
echo
echo "== Infra/DevOps venv check =="
sudo docker exec "$C" /opt/venvs/infra/bin/python -c \
  "import ansible, docker, kubernetes, boto3, ldap3, pydantic; print('infra venv OK')"
echo
echo "== kernels =="
sudo docker exec "$C" /opt/venvs/hub/bin/jupyter kernelspec list
echo
echo "== /home (AD-linked storage; = host /nhdfs) =="
sudo docker exec "$C" ls -la /home
