# Changelog

All notable changes to this project are documented here.
Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added
- **AlmaLinux 9 variant** (`Dockerfile.almalinux` + standalone
  `docker-compose.almalinux.yml`) built on `almalinux:9` with CRB + EPEL 9,
  `nodejs:20`, `python3.12`, `sssd-client`, native `tesseract` & `ffmpeg-free`,
  and isolated `ALMA_*` compose variables (`./state-almalinux`).
- **Expanded AI/ML & Deep Learning stack** (`environments/ai-requirements.txt`):
  added `pydeck`, `folium`, `streamlit-folium`, `shapely`, `geopy`, `catboost`,
  `imbalanced-learn`, `category-encoders`, `feature-engine`, `umap-learn`,
  `mlxtend`, `yellowbrick`, `lime`, `optuna-dashboard`, `torchinfo`, `captum`,
  `onnx`, `onnxruntime`, `hydra-core`, `omegaconf`, `schedulefree`,
  `segmentation-models-pytorch`, `imageio`, `imageio-ffmpeg`, `librosa`,
  `soundfile`, `faster-whisper`, `google-genai`, `ollama`, `litellm`,
  `pydantic-ai`, `smolagents`, `mcp`, `dspy`, `pymupdf`, `beautifulsoup4`,
  `lxml`, `statsforecast`, `arch`, `lifelines`, `pingouin`, `missingno`,
  `networkx`, `graphviz`, `joblib`, `cloudpickle`, `dill` (plus build-time
  verification of `matplotlib`, `numpy`, `pandas`, `scikit-learn`, `torch`,
  `streamlit`, and `pydeck`).
- **Expanded Infra/DevOps stack** (`environments/infra-requirements.txt`):
  added `ipywidgets`, `jupyterlab-widgets`, `uv`, `pip-audit`, `pytest-asyncio`,
  `pytest-benchmark`, `responses`, `respx`, `faker`, `loguru`, `structlog`,
  `tenacity`, `schedule`, `apscheduler`, `watchdog`, `ruamel.yaml`, `tomlkit`,
  `orjson`, `xmltodict`, `jsonschema`, `jsonpath-ng`, `deepdiff`, `gitpython`,
  `websockets`, `grpcio`, `grpcio-tools`, `protobuf`, `sqlmodel`, `asyncpg`,
  `aiosqlite`, `pika`, `kafka-python-ng`, `nats-py`, `podman`,
  `kubernetes-asyncio`, `kr8s`, `python-hcl2`, `yamllint`, `moto`, additional
  GCP/Azure SDKs, `pandas`, `polars`, `duckdb`, `gcsfs`, `adlfs`, `xlsxwriter`,
  `matplotlib`, `plotly`, `ldap3`, `pywinrm`, `pypsrp`, `asyncssh`,
  `cryptography`, `pyOpenSSL`, `pyjwt`, `passlib`, `napalm`, `nornir`,
  `nornir-netmiko`, `scrapli`, `textfsm`, `ntc-templates`, `python-nmap`,
  `ifaddr`, `distro`, OpenTelemetry SDK/OTLP, `prometheus-api-client`,
  `elasticsearch`, `opensearch-py`, `influxdb-client`, `sentry-sdk`.
- **RHEL/UBI9 image variant** (`Dockerfile.rhel`) alongside the existing Ubuntu
  image.
- Base-image flavor selection via `.env` (`JHUB_DOCKERFILE`), `PIP_INDEX_URL`,
  `PYTORCH_INDEX_URL`, parameterized app ports (`GRADIO_PORT`, `FLASK_PORT`,
  `STREAMLIT_PORT`), `STATE_DIR`, and `CONTAINER_NAME`.
- `docs/` documentation set (`PREREQUISITES.md`, `ARCHITECTURE.md`,
  `CONFIGURATION.md`) and this `CHANGELOG.md`.

### Changed
- **Migrated from Miniforge (conda/mamba) to pure PyPI + Python 3.12 `venv`**
  across `Dockerfile`, `Dockerfile.rhel`, `Dockerfile.almalinux`,
  `docker-compose.yml`, `config/jupyterhub_config.py`, and
  `scripts/healthcheck.sh`. Environments now live under
  `/opt/venvs/{hub,infra,ai}` instead of `/opt/conda`, with `streamlit` and
  `gradio` symlinked into `/usr/local/bin` and `pydeck` added to Lab frontend
  extensions.
- `docker-compose.yml`: added `PIP_INDEX_URL` and `PYTORCH_INDEX_URL` build args,
  parameterized app passthrough host ports and `STATE_DIR`, and documented all
  three OS flavors.
- `scripts/healthcheck.sh`: updated venv paths to `/opt/venvs/{hub,infra,ai}`,
  preserved caller env overrides over `.env`, and expanded smoke tests for AI
  (PyTorch, scikit-learn, Streamlit, PyDeck) and Infra imports.

### Fixed
- `scripts/healthcheck.sh` checked the in-container path `/nhdfs`; corrected to
  `/home` (the live mount; host path remains `/nhdfs`).

### Notes
- Current capabilities (baseline at first documented state):
  - Single-container JupyterHub on Ubuntu 24.04 with Miniforge.
  - Host AD auth via SSSD passthrough (PAM service `sshd`); access gated by
    `ALLOWED_GROUPS`; admins via `ADMIN_USERS`.
  - `NhdfsSpawner` (LocalProcessSpawner) homes users at `/home/<user>`
    (= host `/nhdfs/<user>`).
  - GPU passthrough via the `nvidia` runtime; AI kernel ships PyTorch built for
    CUDA 12.8 (Blackwell / sm_120).
  - Two system-wide kernels: **Python (Infra/DevOps)** and **Python (AI/ML)**.
  - Idle-culler stops servers idle > 24h; state persisted in `./state`.

### Known follow-ups
- The RHEL image is written but unbuilt in this environment (no Docker/GPU/AD
  host available here) — build and run `scripts/healthcheck.sh` on the target
  host to validate before relying on it.
