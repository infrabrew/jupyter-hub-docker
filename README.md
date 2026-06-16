# GPU JupyterHub with host AD (SSSD) auth

A single-container JupyterHub for **quinddps01** that:

- passes through the **NVIDIA RTX PRO 4000 Blackwell** GPU,
- authenticates users against the **host's Active Directory** (`local.infrabrew.com`) by
  reusing the host's running **SSSD** — no domain join inside the container,
- spawns each user's notebook server **as their real AD uid**, working inside their
  **`/nhdfs/<username>`** network storage,
- provides two selectable kernels: **Python (Infra/DevOps)** and **Python (AI/ML)**,
- builds on either an **Ubuntu** (default) or a **RHEL/UBI9** base — identical
  features; pick the flavor in `.env`.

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

The two environments are conda envs under `/opt/conda/envs/{infra,ai}`, registered as
system-wide Jupyter kernels — every user sees both in JupyterLab's launcher.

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

## Base image: Ubuntu or RHEL

Two interchangeable bases — same features, auth, kernels, and GPU support:

| Flavor | Dockerfile | Base image |
|---|---|---|
| **Ubuntu** (default) | `Dockerfile` | `ubuntu:24.04` |
| **RHEL** | `Dockerfile.rhel` | `registry.access.redhat.com/ubi9/ubi` (RHEL 9-compatible, no subscription) |

Switch the whole deployment to RHEL by setting these in `.env`, then rebuild:

```bash
# .env
#   JHUB_DOCKERFILE=Dockerfile.rhel
#   IMAGE_TAG=jupyter-hub-docker:rhel
./scripts/build.sh && ./scripts/up.sh
```

To run **both flavors at once** (e.g. Ubuntu on 8001 + RHEL on 8003), give the RHEL
stack a distinct project name, container name and port — see
[docs/CONFIGURATION.md](docs/CONFIGURATION.md#base-image-flavor-ubuntu--rhel).
The RHEL image differs only at the OS layer: SSSD client via `sssd-client`, and
`ffmpeg`/`tesseract` from conda-forge (see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#python-environments--kernels)).

## Log in

Browse to **http://192.168.0.31:8001** and sign in with your **AD username + password**
(bare username, e.g. `coreai`). You must be in the `infrabrew` group. You land in your
`/nhdfs/<username>` directory; pick **Python (Infra/DevOps)** or **Python (AI/ML)**.

## Change the installed packages

Edit `environments/infra-requirements.txt` or `environments/ai-requirements.txt`, then
rebuild: `./scripts/build.sh && ./scripts/up.sh`.

For one-off/personal packages without a rebuild, install into your own space from a
notebook terminal: `pip install --user <pkg>` (persists under your `/nhdfs` HOME).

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
