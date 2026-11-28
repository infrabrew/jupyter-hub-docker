# Architecture

A **single container** runs the whole hub. It deliberately borrows three things
from the host instead of reimplementing them: **identity** (host SSSD/AD),
**GPU** (host NVIDIA runtime), and **storage** (host `/nhdfs` NFS mount).

---

## System overview

```mermaid
flowchart TB
    user["Browser<br/>AD user"]

    subgraph host["Host (quinddps01)"]
        direction TB
        sssd["SSSD<br/>joined to AD<br/>local.infrabrew.com"]
        gpu["NVIDIA GPU<br/>RTX PRO 4000 Blackwell<br/>nvidia runtime"]
        nfs["/nhdfs<br/>(NFS from 192.168.0.4)"]

        subgraph container["Container: jupyterhub-ad"]
            direction TB
            proxy["configurable-http-proxy<br/>:8000"]
            hub["JupyterHub (root)<br/>PAMAuthenticator service=sshd"]
            single["jupyterhub-singleuser<br/>setuid to AD uid<br/>cwd=/home/&lt;user&gt;"]
            kernels["Kernels:<br/>Python (Infra/DevOps)<br/>Python (AI/ML), torch cu128"]
        end
    end

    user -->|"HTTP host:8001 -> :8000"| proxy --> hub
    hub -->|"pam_sss / nsswitch via<br/>/var/lib/sss/pipes"| sssd
    hub -->|spawn| single --> kernels
    single -->|"HOME=/home/&lt;user&gt;"| nfs
    kernels -->|CUDA| gpu
```

Bridges between host and container (all bind-mounts):

| Host path | Container path | Mode | Why |
|---|---|---|---|
| `/var/lib/sss/pipes` | `/var/lib/sss/pipes` | rw | PAM + NSS sockets → AD auth & lookup |
| `/var/lib/sss/mc` | `/var/lib/sss/mc` | ro | SSSD memory cache |
| `/nhdfs` | `/home` | rw | Per-user home/work storage |
| `./config` | `/etc/jupyterhub` | ro | `jupyterhub_config.py` |
| `./pam/sshd` | `/etc/pam.d/sshd` | ro | PAM service definition |
| `./state` | `/srv/jupyterhub` | rw | sqlite DB + cookie secret |

---

## Authentication

Login is PAM, delegated entirely to the host's SSSD. **No credentials are ever
stored** in the image or state.

```mermaid
sequenceDiagram
    participant B as Browser
    participant H as JupyterHub (root)
    participant P as PAM (service "sshd")
    participant S as Host SSSD
    participant AD as Active Directory

    B->>H: username + password
    H->>P: PAMAuthenticator.authenticate (service=sshd)
    P->>S: pam_sss.so via /var/lib/sss/pipes/pam
    S->>AD: bind / verify credentials
    S->>AD: GPO access-control check (logon right)
    AD-->>S: ok + group membership
    S-->>P: auth + acct success
    P-->>H: authenticated
    H->>H: allowed_groups ∩ user groups? admin?
    H-->>B: session (or deny)
```

**Why the PAM service is named `sshd`** — SSSD's AD GPO access-control maps each
PAM service to a Windows *logon right*. `sshd` is mapped to the
**remote-interactive** logon right (what lets these users SSH in). A custom name
like `jupyterhub` is unmapped, so SSSD denies it with **`PAM Error 6`
(PAM_PERM_DENIED)**. Hence `c.PAMAuthenticator.service = "sshd"` and the
bind-mounted `/etc/pam.d/sshd`.

**Authorization** — after authentication, JupyterHub admits the user only if
they are in `ALLOWED_GROUPS` (default `infrabrew`) or are an admin
(`ADMIN_USERS`, default `coreai`). `allow_all` is off.

User/group **resolution** is separate from auth: `nsswitch.conf` routes
`passwd`/`group`/`shadow` to `sss`, so `getent passwd <user>` inside the
container hits the same host SSSD via the `nss` socket.

---

## Spawning notebooks

The hub runs as **root** and uses a `LocalProcessSpawner` subclass
(`NhdfsSpawner`) that **setuid's to the real AD uid** and homes the user in
their network storage.

- `NHDFS_ROOT=/home` (container) = host `/nhdfs`. A user's home/cwd is
  `/home/<username>`.
- The AD account's "real" passwd home (e.g. `/home/coreai` from AD) may not
  exist in the container; `NhdfsSpawner.user_env()` overrides `HOME` to
  `/home/<username>` so the single-user server can write its config/runtime
  dirs.
- `pre_spawn_hook` best-effort creates `/home/<username>` (mode 700, owned by
  the user) if missing — subject to NFS `root_squash` (see
  [PREREQUISITES.md](PREREQUISITES.md#4-user-storage-nhdfs)).
- `default_url=/lab` drops users straight into JupyterLab.

> **Path note:** from the **host** these dirs are `/nhdfs/<user>`; **inside** the
> container they are `/home/<user>` (`NHDFS_ROOT=/home`). Both refer to the same
> NFS storage.

---

## Python environments & kernels

Built with standard Python 3.12 virtual environments (`/opt/venvs/`) and PyPI
(`pip`) — no conda/mamba. Three environments:

| Env | Path | Role | Kernel display name |
|---|---|---|---|
| `hub` | `/opt/venvs/hub` | Runs JupyterHub + JupyterLab (the hub and single-user server) | — |
| `infra` | `/opt/venvs/infra` | Infra/DevOps Python | **Python (Infra/DevOps)** |
| `ai` | `/opt/venvs/ai` | AI/ML Python; **PyTorch from the cu128 wheel index** (Blackwell) | **Python (AI/ML)** |

Kernels are installed **system-wide** (`--prefix /usr/local`), so every user
sees both in the Lab launcher. UI widget extensions (`ipywidgets`,
`jupyterlab_widgets`, `plotly`, `anywidget`, `pydeck`) are installed into
**hub** as well — the Lab front-end is served by `/opt/venvs/hub`, so the
extensions must live there to render, not only in the kernel env. The AI kernel
sets `KERAS_BACKEND=torch`, and `streamlit` / `gradio` are symlinked into
`/usr/local/bin` so they can be launched directly from a JupyterLab terminal.

Package changes go in `environments/{infra,ai}-requirements.txt` followed by a
rebuild; see [CONFIGURATION.md](CONFIGURATION.md#python-environments).

### Base images (Ubuntu / RHEL / AlmaLinux)

The three Python virtual environments build identically on all supported bases —
all Python dependencies come from PyPI + the PyTorch cu128 wheel index. Only the
OS package layer differs:

- **Ubuntu 24.04** (`Dockerfile`): SSSD client via `libpam-sss`/`libnss-sss`;
  `python3` (3.12), `ffmpeg`, `tesseract-ocr`, `libsndfile1`, `graphviz`, and
  `tini` from apt.
- **AlmaLinux 9** (`Dockerfile.almalinux`, `docker-compose.almalinux.yml`):
  enables CRB + EPEL 9 and `nodejs:20`; SSSD client via `sssd-client`;
  `python3.12`, `tesseract`, `ffmpeg-free`, `libsndfile`, and `graphviz` from
  dnf; `tini` as the upstream static binary.
- **RHEL/UBI9** (`Dockerfile.rhel`): enables `nodejs:20`; SSSD client via
  `sssd-client`; `python3.12` from UBI9 AppStream; `imageio-ffmpeg` from PyPI
  supplies an ffmpeg binary (UBI9 omits native `tesseract`/`ffmpeg` without
  EPEL); `tini` as the upstream static binary.

All three authenticate, spawn, and use the GPU identically — the host SSSD and
NVIDIA runtime are base-agnostic. Pick the flavor with `JHUB_DOCKERFILE` or use
`docker-compose.almalinux.yml`; see
[CONFIGURATION.md](CONFIGURATION.md#base-image-flavor-ubuntu--rhel--almalinux).

---

## State, lifecycle & GPU sharing

- **State**: `./state` → `/srv/jupyterhub` holds the sqlite DB and cookie
  secret, so users/servers survive restarts. Back it up to migrate hosts.
- **Idle culling**: the `idle-culler` service stops single-user servers idle
  for **> 24h** (`--timeout=86400`), reclaiming GPU/RAM.
- **GPU**: a single shared GPU is visible to every notebook
  (`NVIDIA_VISIBLE_DEVICES=all`). There is no per-user GPU partitioning — users
  share VRAM cooperatively. Idle culling is the main backstop against leaked
  allocations.
- **Healthcheck**: Docker polls `/hub/health` (90s grace, then every 30s).

---

## Why single-container (not DockerSpawner / Kubernetes)

This deployment favors operational simplicity on one trusted GPU host: one image
to build, host SSSD reused as-is, real AD uids on shared NFS, and direct GPU
access — without running Docker-in-Docker or a cluster. The trade-off is weaker
isolation between users (all single-user servers are processes in one
container); acceptable here because it is an internal, trusted host. See
[SECURITY in the README](../README.md#security-notes).
