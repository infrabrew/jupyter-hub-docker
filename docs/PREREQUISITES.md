# Prerequisites & Host Setup

This container is **not** self-contained — by design it reuses several services
that must already exist and be working **on the host**. It authenticates against
the host's SSSD, passes through the host's GPU, and stores user data on the
host's NFS mount. Get these right *before* building.

> Reference deployment: host **`quinddps01`** (`192.168.0.31`), AD domain
> **`local.infrabrew.com`**, storage NFS server `192.168.0.4`.

---

## 1. Host operating system & Docker

- A Linux host (the reference host runs a systemd distro with SSSD).
- **Docker Engine 24+** with the **Compose v2** plugin (`docker compose version`).
  BuildKit is used (the Dockerfiles use cache mounts) — default in modern Docker.
- The scripts in `scripts/` call `sudo docker compose …`, so the operator needs
  `sudo` rights (or membership in the `docker` group — adjust the scripts if so).

Verify:
```bash
docker version
docker compose version
```

> **Base image flavor is a build-time choice, not a host requirement.** Host
> requirements below are identical for the Ubuntu, RHEL/UBI9, and AlmaLinux 9
> images. The build needs outbound network to the chosen base registry (Docker
> Hub for `ubuntu:24.04` / `almalinux:9`; `registry.access.redhat.com` for UBI9
> — public, no Red Hat subscription), plus PyPI (`pypi.org`), the PyTorch cu128
> wheel index, npmjs, and GitHub (for static `tini` on EL9). See
> [CONFIGURATION.md](CONFIGURATION.md#base-image-flavor-ubuntu--rhel--almalinux).

---

## 2. NVIDIA GPU runtime

The compose file requests `runtime: nvidia`, so the host must expose a Docker
runtime named **`nvidia`** (provided by the NVIDIA Container Toolkit).

Required:
- NVIDIA driver new enough for the GPU. For the **RTX PRO 4000 Blackwell**
  (sm_120) used here that means a **580-series** driver, paired with the
  **CUDA 12.8 (cu128)** PyTorch wheels the AI image installs.
- **NVIDIA Container Toolkit** with the `nvidia` runtime registered.

Verify:
```bash
nvidia-smi                              # host sees the GPU
docker info | grep -i runtimes         # must list: nvidia
docker run --rm --runtime=nvidia \
  -e NVIDIA_VISIBLE_DEVICES=all \
  nvidia/cuda:12.8.0-base-ubuntu24.04 nvidia-smi
```
If `nvidia` is missing from the runtimes list:
```bash
sudo nvidia-ctk runtime configure --runtime=docker
sudo systemctl restart docker
```

---

## 3. Host Active Directory / SSSD

Authentication is **delegated to the host's running SSSD** — there is no domain
join inside the container. The host must already be joined to AD and resolving
users.

Required on the host:
- Host **joined to AD** (e.g. via `realmd`/`adcli`) with **SSSD running**.
- SSSD UNIX sockets present (these are bind-mounted into the container):
  - `/var/lib/sss/pipes/` (the `pam` and `nss` sockets)
  - `/var/lib/sss/mc/` (the memory cache)
- The AD **GPO access-control** must grant the target users the
  **remote-interactive logon right** — the same right used for SSH. This is why
  the container's PAM service is named **`sshd`** (see
  [ARCHITECTURE.md](ARCHITECTURE.md#authentication)).
- An AD group whose members may log in (default **`infrabrew`**) and at least
  one admin user (default **`coreai`**).

Verify on the host:
```bash
systemctl status sssd
getent passwd coreai                    # AD user resolves
id coreai                               # shows the infrabrew group
sudo sssctl user-checks coreai -s sshd -a acct   # expect pam_acct_mgmt: Success
```
If `user-checks` against `sshd` fails, logins will fail in-container with
**`PAM Error 6`** — fix the GPO/logon-right mapping on the host first.

---

## 4. User storage (`/nhdfs`)

Each user is homed in their AD-linked network storage.

Required on the host:
- **`/nhdfs`** mounted on the host (NFS from `192.168.0.4` in the reference
  deployment). Compose bind-mounts host **`/nhdfs` → container `/home`**, and
  `NHDFS_ROOT=/home` makes each user's home `/home/<username>`
  (= host `/nhdfs/<username>`).
- Per-user directories should exist and be owned by the user. The hub tries to
  create a missing `/nhdfs/<user>` on first spawn, but **NFS `root_squash`** can
  block root from doing so — in that case **pre-create** them:
  ```bash
  sudo mkdir -p /nhdfs/<username>
  sudo chown <username>:<primary-group> /nhdfs/<username>
  sudo chmod 700 /nhdfs/<username>
  ```

Verify:
```bash
mount | grep nhdfs
ls -la /nhdfs
```

---

## 5. Network ports

The host must have these ports free (host side of each mapping):

| Host port | → Container | Purpose |
|---:|:---|---|
| `8001` | `8000` | JupyterHub UI (8000 is reserved for a pre-existing hub) |
| `7861` | `7860` | Gradio apps launched inside notebooks |
| `5001` | `5000` | Flask apps |
| `8502` | `8501` | Streamlit apps |

Change `HOST_PORT` in `.env`; change the passthrough ports in
`docker-compose.yml` if they clash.

---

## 6. Bootstrap (fresh host, once prerequisites are met)

```bash
git clone <your-repo-url> jupyter-hub-docker
cd jupyter-hub-docker

cp .env.example .env
$EDITOR .env                 # set HOST_PORT, ALLOWED_GROUPS, ADMIN_USERS, IMAGE_TAG

./scripts/build.sh           # first build is long (pulls cu128 torch + AI stack)
./scripts/up.sh              # start
./scripts/healthcheck.sh     # GPU, AD resolution, kernels, storage smoke tests
```

Then browse to `http://<host>:<HOST_PORT>` and sign in with an AD username +
password (must be in `ALLOWED_GROUPS`).

See [CONFIGURATION.md](CONFIGURATION.md) for every tunable and
[ARCHITECTURE.md](ARCHITECTURE.md) for how the pieces fit together.

---

## Quick preflight checklist

- [ ] `docker compose version` works; operator has `sudo`/docker rights
- [ ] `docker info` lists the **nvidia** runtime; `nvidia-smi` works on host
- [ ] `systemctl status sssd` active; `getent passwd <aduser>` resolves
- [ ] `sssctl user-checks <user> -s sshd -a acct` → **Success**
- [ ] `/var/lib/sss/pipes` and `/var/lib/sss/mc` exist on host
- [ ] `/nhdfs` mounted; target users have owned home dirs
- [ ] Host ports 8001 / 7861 / 5001 / 8502 free
- [ ] `.env` filled in
