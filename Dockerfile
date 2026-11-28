# syntax=docker/dockerfile:1
#
# GPU JupyterHub with host AD (SSSD) authentication — Ubuntu 24.04 (PyPI / venv).
# - Authenticates & resolves users via the host's running SSSD (sockets bind-mounted).
# - Spawns each user's notebook server as their real AD uid (LocalProcessSpawner).
# - Uses standard Python 3.12 virtual environments (/opt/venvs/{hub,infra,ai}) and
#   PyPI (pip) — no conda/mamba.
# - Ships two selectable kernels: "Python (Infra/DevOps)" and "Python (AI/ML)".
#
FROM ubuntu:24.04

LABEL maintainer="coreai" \
      description="GPU JupyterHub + host AD (SSSD) auth, Infra/DevOps + AI/ML kernels (Ubuntu 24.04, PyPI)"

ARG DEBIAN_FRONTEND=noninteractive
ARG PIP_INDEX_URL=https://pypi.org/simple
ARG PYTORCH_INDEX_URL=https://download.pytorch.org/whl/cu128

ENV LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    VENV_ROOT=/opt/venvs \
    HUB_VENV=/opt/venvs/hub \
    PATH=/opt/venvs/hub/bin:/usr/local/bin:/usr/bin:/bin \
    PIP_INDEX_URL=${PIP_INDEX_URL} \
    PIP_DISABLE_PIP_VERSION_CHECK=1

# ---------------------------------------------------------------------------
# System packages
#   python3 / python3-venv / python3-dev / python3-pip : Python 3.12 + venvs
#   libpam-sss / libnss-sss : SSSD client libs -> talk to the host's SSSD
#   nodejs / npm            : configurable-http-proxy for JupyterHub
#   ffmpeg/libgl1/...       : runtime libs for OpenCV / audio / CV / ML stack
#   tesseract-ocr           : OCR backend for pytesseract
#   graphviz                : graph rendering backend for python graphviz
# ---------------------------------------------------------------------------
RUN apt-get update && apt-get install -y --no-install-recommends \
        python3 python3-venv python3-dev python3-pip \
        ca-certificates curl wget git bzip2 xz-utils unzip \
        libpam-sss libnss-sss \
        nodejs npm \
        tini \
        sudo procps less vim-tiny nano openssh-client iputils-ping \
        build-essential pkg-config \
        libffi-dev libssl-dev libxml2-dev libxslt1-dev \
        tesseract-ocr \
        ffmpeg libgl1 libglib2.0-0 libgomp1 libsndfile1 graphviz \
    && rm -rf /var/lib/apt/lists/*

# configurable-http-proxy (JupyterHub's default proxy)
RUN npm install -g configurable-http-proxy && npm cache clean --force

# ---------------------------------------------------------------------------
# NSS: resolve AD users via the host's SSSD sockets (bind-mounted at runtime).
# (PAM service files are copied near the end so editing them doesn't bust the
#  expensive venv/pip layer cache.)
# ---------------------------------------------------------------------------
COPY nss/nsswitch.conf /etc/nsswitch.conf
COPY pam/jupyterhub    /etc/pam.d/jupyterhub

# ---------------------------------------------------------------------------
# Hub venv (/opt/venvs/hub): JupyterHub + JupyterLab (hub & single-user server)
# ---------------------------------------------------------------------------
RUN --mount=type=cache,target=/root/.cache/pip \
    python3 -m venv ${HUB_VENV} \
    && ${HUB_VENV}/bin/pip install --upgrade pip setuptools wheel \
    && ${HUB_VENV}/bin/pip install \
        "jupyterhub>=5,<6" \
        "jupyterlab>=4,<5" \
        notebook \
        jupyterlab-git \
        jupyterhub-idle-culler

# ---------------------------------------------------------------------------
# Infra / DevOps venv (/opt/venvs/infra) -> kernel "Python (Infra/DevOps)"
# ---------------------------------------------------------------------------
COPY environments/infra-requirements.txt /tmp/infra-requirements.txt
RUN --mount=type=cache,target=/root/.cache/pip \
    python3 -m venv ${VENV_ROOT}/infra \
    && ${VENV_ROOT}/infra/bin/pip install --upgrade pip setuptools wheel \
    && ${VENV_ROOT}/infra/bin/pip install -r /tmp/infra-requirements.txt \
    && ${VENV_ROOT}/infra/bin/python -m ipykernel install \
         --prefix /usr/local --name infra --display-name "Python (Infra/DevOps)" \
    && rm -f /tmp/infra-requirements.txt

# ---------------------------------------------------------------------------
# AI / ML venv (/opt/venvs/ai) -> kernel "Python (AI/ML)"
#   PyTorch from the cu128 wheel index = Blackwell (sm_120) support, driver 580.
#   Split into two layers so requirements edits don't re-download PyTorch.
# ---------------------------------------------------------------------------
RUN --mount=type=cache,target=/root/.cache/pip \
    python3 -m venv ${VENV_ROOT}/ai \
    && ${VENV_ROOT}/ai/bin/pip install --upgrade pip setuptools wheel \
    && ${VENV_ROOT}/ai/bin/pip install \
         torch torchvision torchaudio --index-url "${PYTORCH_INDEX_URL}"

COPY environments/ai-requirements.txt /tmp/ai-requirements.txt
RUN --mount=type=cache,target=/root/.cache/pip \
    ${VENV_ROOT}/ai/bin/pip install -r /tmp/ai-requirements.txt \
    && ${VENV_ROOT}/ai/bin/python -c "\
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
assert ('/cu' not in os.environ.get('PYTORCH_INDEX_URL', '') or torch.version.cuda), 'Expected CUDA PyTorch wheel'; \
print('AI venv OK:', torch.__version__, 'CUDA:', torch.version.cuda, '| streamlit', st.__version__, '| pydeck', pdk.__version__)" \
    && ${VENV_ROOT}/ai/bin/python -m ipykernel install \
         --prefix /usr/local --name ai --display-name "Python (AI/ML)" \
    && ${HUB_VENV}/bin/python -c "import json,pathlib; p=pathlib.Path('/usr/local/share/jupyter/kernels/ai/kernel.json'); d=json.loads(p.read_text()); d.setdefault('env',{})['KERAS_BACKEND']='torch'; p.write_text(json.dumps(d,indent=2))" \
    && ln -sf ${VENV_ROOT}/ai/bin/streamlit /usr/local/bin/streamlit \
    && ln -sf ${VENV_ROOT}/ai/bin/gradio /usr/local/bin/gradio \
    && rm -f /tmp/ai-requirements.txt

# PAM service for the hub. Named "sshd" so the host's SSSD AD GPO grants the
# remote-interactive logon right (a custom name returns PAM Error 6). Copied
# late (runtime config, not a build input) to preserve the venv-layer cache.
COPY pam/sshd /etc/pam.d/sshd

# Frontend extensions in the Lab-serving (hub) venv so ipywidgets, Plotly,
# anywidget, and pydeck actually RENDER in the JupyterLab UI. Their JS/Lab
# extensions must live in the env that serves Lab (the single-user server runs
# from /opt/venvs/hub), not only the kernel venv.
RUN --mount=type=cache,target=/root/.cache/pip \
    ${HUB_VENV}/bin/pip install ipywidgets jupyterlab_widgets plotly anywidget pydeck

EXPOSE 8000
ENTRYPOINT ["tini", "-g", "--"]
CMD ["jupyterhub", "-f", "/etc/jupyterhub/jupyterhub_config.py"]
