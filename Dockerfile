# syntax=docker/dockerfile:1
#
# GPU JupyterHub with host AD (SSSD) authentication.
# - Authenticates & resolves users via the host's running SSSD (sockets bind-mounted).
# - Spawns each user's notebook server as their real AD uid (LocalProcessSpawner).
# - Ships two selectable kernels: "Python (Infra/DevOps)" and "Python (AI/ML)".
#
FROM ubuntu:24.04

LABEL maintainer="coreai" \
      description="GPU JupyterHub + host AD (SSSD) auth, Infra/DevOps + AI/ML kernels"

ARG DEBIAN_FRONTEND=noninteractive
ENV LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    CONDA_DIR=/opt/conda \
    PATH=/opt/conda/bin:/usr/local/bin:/usr/bin:/bin

# ---------------------------------------------------------------------------
# System packages
#   libpam-sss / libnss-sss : SSSD client libs -> talk to the host's SSSD
#   nodejs / npm            : configurable-http-proxy for JupyterHub
#   ffmpeg/libgl1/...       : runtime libs for OpenCV / CV stack
#   tesseract-ocr           : OCR backend for pytesseract
# ---------------------------------------------------------------------------
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl wget git bzip2 xz-utils \
        libpam-sss libnss-sss \
        nodejs npm \
        tini \
        sudo procps less vim-tiny nano openssh-client iputils-ping \
        build-essential \
        tesseract-ocr \
        ffmpeg libgl1 libglib2.0-0 \
    && rm -rf /var/lib/apt/lists/*

# configurable-http-proxy (JupyterHub's default proxy)
RUN npm install -g configurable-http-proxy && npm cache clean --force

# ---------------------------------------------------------------------------
# NSS: resolve AD users via the host's SSSD sockets (bind-mounted at runtime).
# (PAM service files are copied near the end so editing them doesn't bust the
#  expensive conda/env layer cache.)
# ---------------------------------------------------------------------------
COPY nss/nsswitch.conf /etc/nsswitch.conf
COPY pam/jupyterhub    /etc/pam.d/jupyterhub

# ---------------------------------------------------------------------------
# Miniforge (conda + mamba)
# ---------------------------------------------------------------------------
RUN curl -fsSL -o /tmp/miniforge.sh \
        "https://github.com/conda-forge/miniforge/releases/latest/download/Miniforge3-Linux-x86_64.sh" \
    && bash /tmp/miniforge.sh -b -p ${CONDA_DIR} \
    && rm -f /tmp/miniforge.sh \
    && conda config --system --set always_yes true \
    && conda config --system --set channel_priority strict \
    && conda clean -afy

# ---------------------------------------------------------------------------
# Base env: JupyterHub + JupyterLab (the hub & single-user machinery)
# ---------------------------------------------------------------------------
RUN mamba install -n base -c conda-forge \
        python=3.12 \
        jupyterhub=5.* \
        jupyterlab=4.* \
        notebook \
        jupyterlab-git \
        jupyterhub-idle-culler \
    && mamba clean -afy

# ---------------------------------------------------------------------------
# Infra / DevOps environment  ->  kernel "Python (Infra/DevOps)"
# ---------------------------------------------------------------------------
COPY environments/infra-requirements.txt /tmp/infra-requirements.txt
RUN --mount=type=cache,target=/root/.cache/pip \
    mamba create -n infra -c conda-forge python=3.12 pip \
    && /opt/conda/envs/infra/bin/pip install -r /tmp/infra-requirements.txt \
    && /opt/conda/envs/infra/bin/python -m ipykernel install \
         --prefix /usr/local --name infra --display-name "Python (Infra/DevOps)" \
    && mamba clean -afy

# ---------------------------------------------------------------------------
# AI / ML environment  ->  kernel "Python (AI/ML)"
#   PyTorch from the cu128 index = Blackwell (sm_120) support, driver 580.
#   Split into two layers so a requirements conflict doesn't re-download torch.
# ---------------------------------------------------------------------------
RUN --mount=type=cache,target=/root/.cache/pip \
    mamba create -n ai -c conda-forge python=3.12 pip \
    && /opt/conda/envs/ai/bin/pip install \
         torch torchvision torchaudio --index-url https://download.pytorch.org/whl/cu128 \
    && mamba clean -afy

COPY environments/ai-requirements.txt /tmp/ai-requirements.txt
RUN --mount=type=cache,target=/root/.cache/pip \
    /opt/conda/envs/ai/bin/pip install -r /tmp/ai-requirements.txt \
    && /opt/conda/envs/ai/bin/python -m ipykernel install \
         --prefix /usr/local --name ai --display-name "Python (AI/ML)" \
    && /opt/conda/bin/python -c "import json,pathlib; p=pathlib.Path('/usr/local/share/jupyter/kernels/ai/kernel.json'); d=json.loads(p.read_text()); d.setdefault('env',{})['KERAS_BACKEND']='torch'; p.write_text(json.dumps(d,indent=2))" \
    && mamba clean -afy

# PAM service for the hub. Named "sshd" so the host's SSSD AD GPO grants the
# remote-interactive logon right (a custom name returns PAM Error 6). Copied
# late (runtime config, not a build input) to preserve the env-layer cache.
COPY pam/sshd /etc/pam.d/sshd

# Frontend extensions in the Lab-serving (base) env so ipywidgets, Plotly and
# anywidget actually RENDER in the JupyterLab UI. Their JS/Lab extensions must
# live in the env that serves Lab (the single-user server runs from base), not
# just the kernel env. Installed with pip => same versions as the AI kernel.
# Late layer + pip cache => heavy conda/torch layers stay cached; fast rebuilds.
RUN --mount=type=cache,target=/root/.cache/pip \
    /opt/conda/bin/pip install ipywidgets jupyterlab_widgets plotly anywidget \
    && mamba clean -afy

EXPOSE 8000
ENTRYPOINT ["tini", "-g", "--"]
CMD ["jupyterhub", "-f", "/etc/jupyterhub/jupyterhub_config.py"]
