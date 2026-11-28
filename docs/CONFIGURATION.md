# Configuration Reference

Everything you can tune, where it lives, and whether a change needs a **restart**
(`./scripts/up.sh`) or a full **rebuild** (`./scripts/build.sh && ./scripts/up.sh`).

| Layer | File | Apply with |
|---|---|---|
| Deploy settings | `.env` | restart |
| Container wiring (ports, mounts, GPU) | `docker-compose.yml` | restart |
| Hub behavior | `config/jupyterhub_config.py` (bind-mounted ro) | restart |
| Installed packages | `environments/*.txt` | **rebuild** |
| Auth plumbing | `nss/nsswitch.conf`, `pam/*` | **rebuild** (baked) / restart (`pam/sshd` is also bind-mounted) |

---

## `.env`

Copied from `.env.example`. Excluded from git by `.gitignore`.

| Variable | Default | Meaning |
|---|---|---|
| `HOST_PORT` | `8001` | Host port for the hub UI (container always listens on `8000`). `8000` is reserved for a pre-existing hub. |
| `GRADIO_PORT` / `FLASK_PORT` / `STREAMLIT_PORT` | `7861` / `5001` / `8502` | Host ports mapped to in-container Gradio (`7860`), Flask (`5000`), and Streamlit (`8501`). |
| `IMAGE_TAG` | `jupyter-hub-docker:latest` | Image name:tag built and run. |
| `JHUB_DOCKERFILE` | `Dockerfile` | Base image flavor: `Dockerfile` (Ubuntu 24.04), `Dockerfile.rhel` (RHEL/UBI9), or `Dockerfile.almalinux` (AlmaLinux 9). |
| `PIP_INDEX_URL` | `https://pypi.org/simple` | PyPI index URL used for `pip install` during build and at runtime. |
| `PYTORCH_INDEX_URL` | `https://download.pytorch.org/whl/cu128` | PyTorch wheel index URL for the AI venv. |
| `CONTAINER_NAME` | `jupyterhub-ad` | Container name. Override only to run a second container alongside the first. |
| `STATE_DIR` | `./state` | Host directory bind-mounted to `/srv/jupyterhub`. |
| `ALLOWED_GROUPS` | `infrabrew` | Comma-separated AD group(s) whose members may log in. |
| `ADMIN_USERS` | `coreai` | Comma-separated AD usernames with hub admin rights. |

---

## Base image flavor (Ubuntu / RHEL / AlmaLinux)

The image can be built on Ubuntu 24.04, RHEL/UBI9, or AlmaLinux 9 — same
JupyterHub config, PyPI `/opt/venvs/{hub,infra,ai}` environments, kernels, auth,
and GPU support. Selected by `JHUB_DOCKERFILE` in `.env`, or launched directly
via `docker-compose.almalinux.yml`.

| Flavor | Dockerfile | Base image | OS-layer differences |
|---|---|---|---|
| Ubuntu (default) | `Dockerfile` | `ubuntu:24.04` | SSSD via `libpam-sss`/`libnss-sss`; `python3`, `ffmpeg`, `tesseract-ocr`, `tini` from apt |
| AlmaLinux | `Dockerfile.almalinux` | `almalinux:9` | Enables CRB + EPEL 9 + `nodejs:20`; SSSD via `sssd-client`; `python3.12`, `ffmpeg-free`, `tesseract` from dnf; `tini` static binary |
| RHEL | `Dockerfile.rhel` | `registry.access.redhat.com/ubi9/ubi` | Enables `nodejs:20`; SSSD via `sssd-client`; `python3.12` from UBI9 AppStream; `imageio-ffmpeg` from PyPI; `tini` static binary |

The PyPI virtual environment layers (`/opt/venvs/{hub,infra,ai}`, kernels,
PyTorch cu128) are identical across all three — only the OS package layer changes.

**Run AlmaLinux via its dedicated compose file**:
```bash
sudo docker compose -f docker-compose.almalinux.yml up -d --build
```
To run AlmaLinux **alongside** Ubuntu (avoiding port collisions):
```bash
ALMA_HOST_PORT=8002 ALMA_GRADIO_PORT=7862 ALMA_FLASK_PORT=5002 ALMA_STREAMLIT_PORT=8503 \
  sudo -E docker compose -f docker-compose.almalinux.yml up -d --build
```

**Switch the default deployment** (one flavor at a time):
```bash
# .env
JHUB_DOCKERFILE=Dockerfile.almalinux   # or Dockerfile.rhel
IMAGE_TAG=jupyter-hub-docker:almalinux # or jupyter-hub-docker:rhel
```
```bash
./scripts/build.sh && ./scripts/up.sh
```

**Run RHEL alongside Ubuntu** (Ubuntu stays on 8001; RHEL on a separate project,
container name, state dir, and port):
```bash
COMPOSE_PROJECT_NAME=jhub-rhel \
CONTAINER_NAME=jupyterhub-ad-rhel \
STATE_DIR=./state-rhel \
JHUB_DOCKERFILE=Dockerfile.rhel \
IMAGE_TAG=jupyter-hub-docker:rhel \
HOST_PORT=8003 GRADIO_PORT=7863 FLASK_PORT=5003 STREAMLIT_PORT=8504 \
  sudo -E docker compose up -d --build
```
Both stacks share the host SSSD, GPU, and `/nhdfs` — fine for testing, but they
compete for VRAM.

---

## `docker-compose.yml`

What you'll most often change:

- **GPU visibility** — `NVIDIA_VISIBLE_DEVICES: all`. Set to a UUID/index list
  (e.g. `0`) to restrict. `NVIDIA_DRIVER_CAPABILITIES: compute,utility`.
- **Storage root** — `NHDFS_ROOT: /home` and the bind-mount `/nhdfs:/home`. The
  hub homes users at `${NHDFS_ROOT}/<username>`. Change **both** together to
  relocate user storage.
- **Ports** — hub `${HOST_PORT}:8000`, plus app passthroughs for tools launched
  inside notebooks:

  | Mapping | Tool |
  |---|---|
  | `7861:7860` | Gradio |
  | `5001:5000` | Flask |
  | `8502:8501` | Streamlit |

  Add more `HOST:CONTAINER` lines for other apps.
- **Bind-mounts** — the SSSD sockets, `/nhdfs`, `./config`, `./pam/sshd`,
  `./state` (see [ARCHITECTURE.md](ARCHITECTURE.md#system-overview) for the full
  table). The two `/var/lib/sss/*` mounts and `/nhdfs` are host dependencies.
- **Healthcheck** — `GET /hub/health`, 90s `start_period`, 30s `interval`.
- **`restart: unless-stopped`** — the container comes back after host reboots.

---

## `config/jupyterhub_config.py`

Bind-mounted read-only, so edits apply on **restart** (no rebuild).

| Setting | Value | Notes |
|---|---|---|
| `c.JupyterHub.bind_url` | `http://0.0.0.0:8000` | Internal listen address. |
| `c.PAMAuthenticator.service` | `sshd` | Must map to the AD logon right — see [ARCHITECTURE.md](ARCHITECTURE.md#authentication). |
| `c.PAMAuthenticator.open_sessions` | `False` | No logind in-container. |
| `c.PAMAuthenticator.allowed_groups` | from `ALLOWED_GROUPS` | Login gate. |
| `c.Authenticator.admin_users` | from `ADMIN_USERS` | |
| `c.Authenticator.allow_all` | `False` | No implicit allow. |
| `NHDFS_ROOT` | env `/home` | Base for per-user homes. |
| `c.Spawner.default_url` | `/lab` | Land in JupyterLab. |
| `c.Spawner.start_timeout` | `180` | Raise for slow NFS/first-spawn. |
| `c.Spawner.http_timeout` | `120` | |
| `idle-culler --timeout` | `86400` (24h) | Stop idle servers; reclaim GPU/RAM. |
| `c.JupyterHub.shutdown_on_logout` | `False` | Server keeps running after logout. |

Common edits:
- **Add an allowed group**: set `ALLOWED_GROUPS=infrabrew,datasci` in `.env`,
  restart. (The config reads the env var.)
- **Change idle timeout**: edit `--timeout=` in the `idle-culler` service,
  restart.
- **Relocate storage**: change `NHDFS_ROOT` (compose env) **and** the
  `/nhdfs:/home` mount.

---

## Python environments

Two requirement files drive the kernels (rebuild to apply):

- `environments/infra-requirements.txt` → **Python (Infra/DevOps)** kernel
- `environments/ai-requirements.txt` → **Python (AI/ML)** kernel

> **PyTorch is intentionally not pinned in `ai-requirements.txt`.** It is
> installed separately in the Dockerfile from the **cu128** index
> (`--index-url https://download.pytorch.org/whl/cu128`) for Blackwell/sm_120
> support. Keep `torch`/`torchvision`/`torchaudio` out of the requirements file
> so a requirements conflict can't silently pull a non-CUDA build. To move CUDA
> versions, edit the `--index-url` in the Dockerfile's AI layer.

Rebuild after editing:
```bash
./scripts/build.sh && ./scripts/up.sh
```
For one-off, per-user packages without a rebuild, users can create a personal
venv under their `/nhdfs` home (`python3 -m venv ~/venvs/custom`) and register
it with `ipykernel install --user`.

---

## Auth plumbing (rarely changed)

- `nss/nsswitch.conf` — routes `passwd`/`group`/`shadow` to `sss`. Baked into
  the image (rebuild to change).
- `pam/sshd` — the PAM stack for the hub's authenticator; delegates to
  `pam_sss.so`. **Bind-mounted** read-only *and* baked in, so a change applies
  on restart (the mount wins at runtime).
- `pam/jupyterhub` — legacy/alternate PAM service file, baked in. Not used while
  `c.PAMAuthenticator.service = "sshd"`.

---

## Scripts

| Script | Action |
|---|---|
| `scripts/build.sh` | `sudo docker compose build` (long; pulls cu128 torch + AI stack) |
| `scripts/up.sh` | `mkdir -p state` then `docker compose up -d` + `ps` |
| `scripts/down.sh` | `docker compose down` (state preserved) |
| `scripts/logs.sh` | `docker compose logs -f` |
| `scripts/healthcheck.sh` | Smoke tests: hub API, AD resolution, GPU + torch, kernels, storage |

All accept extra args passed straight through to `docker compose`
(e.g. `./scripts/build.sh --no-cache`).
