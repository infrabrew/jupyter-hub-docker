# GPU JupyterHub with host AD (SSSD) auth

A single-container JupyterHub for **quinddps01** that:

- passes through the **NVIDIA RTX PRO 4000 Blackwell** GPU,
- authenticates users against the **host's Active Directory** (`local.infrabrew.com`) by
  reusing the host's running **SSSD** — no domain join inside the container,
- spawns each user's notebook server **as their real AD uid**, working inside their
  **`/nhdfs/<username>`** network storage,
- provides two selectable kernels: **Python (Infra/DevOps)** and **Python (AI/ML)** (pure **PyPI + Python 3.12 `venv`**, no conda/mamba),
- builds on **Ubuntu 24.04** (default), **RHEL/UBI9**, or **AlmaLinux 9** — identical
  features; pick the flavor in `.env` or run `docker-compose.almalinux.yml` directly.

Deployed at `/opt/app/jupyter-hub-docker`. URL: **http://192.168.0.31:8001**

---

## Documentation

- **[docs/PREREQUISITES.md](docs/PREREQUISITES.md)** — host requirements (Docker, NVIDIA runtime, SSSD/AD, `/nhdfs`, ports) and a fresh-host bootstrap + preflight checklist.
- **[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)** — diagrams of the auth, spawn, and storage flows, plus the single-container design rationale.
- **[docs/CONFIGURATION.md](docs/CONFIGURATION.md)** — every tunable (`.env`, `docker-compose.yml`, `jupyterhub_config.py`, environments, scripts).
- **[CHANGELOG.md](CHANGELOG.md)** — notable changes.

---

## How it works

| Concern | Mechanism |
|---|---|
| **Login** | `PAMAuthenticator` (PAM service **`sshd`**) → `pam_sss.so` → host SSSD socket (`/var/lib/sss/pipes/pam`, bind-mounted). Service is named `sshd` so SSSD's AD **GPO access-control** maps it to the remote-interactive logon right; a custom name like `jupyterhub` is unmapped and SSSD denies it with `PAM Error 6`. |
| **User/group lookup** | `nsswitch.conf` uses `sss` → host SSSD socket (`/var/lib/sss/pipes/nss`). |
| **Access control** | Only members of the `infrabrew` AD group (`ALLOWED_GROUPS`) may log in. Admin: `coreai`. |
| **Notebook spawn** | `LocalProcessSpawner`; hub runs as root and setuid's to the AD uid; cwd/HOME = `/home/<username>` (= host `/nhdfs/<username>`). |
| **GPU** | `runtime: nvidia` + `NVIDIA_VISIBLE_DEVICES=all`; AI env ships PyTorch built for CUDA 12.8 (Blackwell). |
| **Storage** | Host `/nhdfs` (NFS from 192.168.0.4) bind-mounted at container `/home` (`NHDFS_ROOT=/home`); each user's home is `/home/<username>`. |
| **State** | `./state/` → `/srv/jupyterhub` (sqlite DB + cookie secret). |

The environments are standard Python 3.12 virtual environments installed from PyPI
under `/opt/venvs/{hub,infra,ai}` (with PyTorch pulled from the CUDA 12.8 wheel index),
registered as system-wide Jupyter kernels — every user sees both in JupyterLab's launcher.

---

## Operate

```bash
cd /opt/app/jupyter-hub-docker

./scripts/build.sh        # build the image (first build is long)
./scripts/up.sh           # start
./scripts/logs.sh         # tail logs
./scripts/healthcheck.sh  # smoke tests (GPU, AD resolution, kernels, storage)
./scripts/down.sh         # stop (state preserved)
```

Configuration lives in `.env` (`HOST_PORT`, `ALLOWED_GROUPS`, `ADMIN_USERS`, `IMAGE_TAG`,
`JHUB_DOCKERFILE`). Editing `config/jupyterhub_config.py` only requires a restart
(`./scripts/up.sh`), not a rebuild — it is bind-mounted read-only.

## Base image: Ubuntu, RHEL, or AlmaLinux

Three interchangeable bases (all using PyPI + Python 3.12 `venv`, no conda/mamba) —
same features, auth, kernels, and GPU support:

| Flavor | Dockerfile | Base image |
|---|---|---|
| **Ubuntu** (default) | `Dockerfile` | `ubuntu:24.04` |
| **RHEL** | `Dockerfile.rhel` | `registry.access.redhat.com/ubi9/ubi` (RHEL 9-compatible, no subscription) |
| **AlmaLinux** | `Dockerfile.almalinux` | `almalinux:9` (RHEL 9-compatible with CRB + EPEL 9) |

Run **AlmaLinux** directly with its standalone compose file:

```bash
sudo docker compose -f docker-compose.almalinux.yml up -d --build
```

Or switch the default deployment in `.env`, then rebuild:

```bash
# .env
#   JHUB_DOCKERFILE=Dockerfile.almalinux   # or Dockerfile.rhel
#   IMAGE_TAG=jupyter-hub-docker:almalinux # or jupyter-hub-docker:rhel
./scripts/build.sh && ./scripts/up.sh
```

To run **multiple flavors at once** (e.g. Ubuntu on 8001 + AlmaLinux on 8002), use
distinct ports and container names — see
[docs/CONFIGURATION.md](docs/CONFIGURATION.md#base-image-flavor-ubuntu--rhel--almalinux).
The images differ only at the OS layer (see
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#python-environments--kernels)).

## Log in

Browse to **http://192.168.0.31:8001** and sign in with your **AD username + password**
(bare username, e.g. `coreai`). You must be in the `infrabrew` group. You land in your
`/nhdfs/<username>` directory; pick **Python (Infra/DevOps)** or **Python (AI/ML)**.

## Change the installed packages

Edit `environments/infra-requirements.txt` or `environments/ai-requirements.txt`, then
rebuild: `./scripts/build.sh && ./scripts/up.sh`.

For one-off/personal packages without a rebuild, create a personal venv inside your
`/nhdfs` HOME from a notebook terminal:

```bash
python3 -m venv ~/venvs/custom
~/venvs/custom/bin/pip install ipykernel <pkg>
~/venvs/custom/bin/python -m ipykernel install --user --name custom --display-name "Python (Custom)"
```

## Using Claude (the AI env bundles `anthropic` + `langchain-anthropic`)

Latest model IDs: **Opus 4.8** `claude-opus-4-8`, **Sonnet 4.6** `claude-sonnet-4-6`,
**Haiku 4.5** `claude-haiku-4-5-20251001`. Set `ANTHROPIC_API_KEY` in your notebook env.

---

## Security notes

- The container runs as **root** and mounts the host **SSSD pam/nss sockets** — this is
  required to authenticate and to spawn notebooks as the real AD user. Effectively the
  container can authenticate any `infrabrew` member; access is gated by `ALLOWED_GROUPS`
  and this is a trusted internal host.
- Serves **plain HTTP on the LAN** (8001). Put a TLS reverse proxy in front before
  exposing it beyond the LAN.

## Troubleshooting

- **Login denied with `PAM Error 6` (Permission denied):** SSSD AD GPO access-control
  rejected the PAM service name. This deployment uses `service = "sshd"` (mapped to the
  remote-interactive logon right). Verify with
  `sudo sssctl user-checks <user> -s sshd -a acct` (expect `pam_acct_mgmt: Success`).
- **Login fails for a valid user:** confirm they're in `infrabrew`
  (`docker exec jupyterhub-ad id <user>`) and that SSSD resolves them
  (`docker exec jupyterhub-ad getent passwd <user>`). If empty, the host SSSD or the
  bind-mounted `/var/lib/sss/pipes` is the problem — check `systemctl status sssd` on the host.
- **No GPU in notebooks:** `docker exec jupyterhub-ad nvidia-smi`. If absent, verify the
  `nvidia` Docker runtime on the host and that `runtime: nvidia` is set in compose.
- **Spawn fails with permission/HOME errors:** ensure `/nhdfs/<user>` exists and is owned
  by the user (NFS `root_squash` can block root from creating it — pre-create it).

## Rollback

```bash
cd /opt/app/jupyter-hub-docker && ./scripts/down.sh
# optional: sudo docker image rm jupyter-hub-docker:latest
```

Self-contained: nothing outside this directory is modified, and other deployments
(the existing JupyterHub, marimo, ollama, etc.) are untouched.
