# Changelog

All notable changes to this project are documented here.
Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added
- **RHEL/UBI9 image variant** (`Dockerfile.rhel`) alongside the existing Ubuntu
  image. Functional parity (same config, kernels, host-SSSD auth, GPU); OS layer
  uses `sssd-client`, `ffmpeg`/`tesseract` from conda-forge, and a static `tini`.
- Base-image flavor selection via `.env` (`JHUB_DOCKERFILE`) plus `CONTAINER_NAME`
  so the RHEL container can run standalone or alongside the Ubuntu one.
- `docs/` documentation set:
  - `PREREQUISITES.md` — host requirements (Docker, NVIDIA runtime, SSSD/AD,
    `/nhdfs` storage, ports) and a fresh-host bootstrap + preflight checklist.
  - `ARCHITECTURE.md` — system/auth/spawn diagrams, the single-container
    rationale, and the Ubuntu/RHEL base-image differences.
  - `CONFIGURATION.md` — consolidated reference for `.env`, compose,
    `jupyterhub_config.py`, environments, scripts, and flavor selection.
- This `CHANGELOG.md`.

### Changed
- `docker-compose.yml`: parameterized `build.dockerfile` (`JHUB_DOCKERFILE`) and
  `container_name` (`CONTAINER_NAME`). Defaults preserve the existing Ubuntu
  behavior exactly.
- `scripts/healthcheck.sh`: reads `CONTAINER_NAME`/`HOST_PORT` from `.env` so it
  works for either flavor.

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
