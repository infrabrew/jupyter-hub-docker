# JupyterHub configuration — GPU + host AD (SSSD) auth, single-container model.
#
# Auth flow:  browser -> JupyterHub (PAMAuthenticator, service "jupyterhub")
#             -> pam_sss.so -> host SSSD (sockets bind-mounted) -> AD.
# Spawn flow: JupyterHub (root) -> LocalProcessSpawner -> setuid to the real
#             AD uid -> jupyterhub-singleuser, cwd = /nhdfs/<username>.
import os

from jupyterhub.spawner import LocalProcessSpawner

c = get_config()  # noqa: F821

# ---------------------------------------------------------------------------
# Network (everything runs inside one container; published by docker-compose)
# ---------------------------------------------------------------------------
c.JupyterHub.bind_url = "http://0.0.0.0:8000"
c.JupyterHub.hub_ip = "127.0.0.1"

# ---------------------------------------------------------------------------
# Persistent state (bind-mounted at /srv/jupyterhub)
# ---------------------------------------------------------------------------
c.JupyterHub.db_url = "sqlite:////srv/jupyterhub/jupyterhub.sqlite"
c.JupyterHub.cookie_secret_file = "/srv/jupyterhub/jupyterhub_cookie_secret"
c.ConfigurableHTTPProxy.pid_file = "/srv/jupyterhub/jupyterhub-proxy.pid"

# ---------------------------------------------------------------------------
# Authentication — PAM, delegated to the host's SSSD (realmd / AD)
# ---------------------------------------------------------------------------
c.JupyterHub.authenticator_class = "pam"  # -> jupyterhub.auth.PAMAuthenticator
# Use a PAM service name the host's SSSD AD GPO access-control maps to a logon
# right. "sshd" => remote-interactive logon (the same right that lets these
# users SSH in). A custom name like "jupyterhub" is unmapped, so SSSD denies it
# with PAM_PERM_DENIED (6). /etc/pam.d/sshd is bind-mounted and delegates to
# pam_sss; no credentials are stored anywhere.
c.PAMAuthenticator.service = "sshd"
# No systemd/logind in the container -> don't try to open PAM sessions.
c.PAMAuthenticator.open_sessions = False

# Restrict logins to members of these AD group(s) (comma-separated via env).
_allowed_groups = os.environ.get("ALLOWED_GROUPS", "infrabrew")
c.PAMAuthenticator.allowed_groups = {
    g.strip() for g in _allowed_groups.split(",") if g.strip()
}

# Admin AD usernames (comma-separated via env). Admins may always log in.
_admin_users = os.environ.get("ADMIN_USERS", "coreai")
c.Authenticator.admin_users = {
    u.strip() for u in _admin_users.split(",") if u.strip()
}

# Only allowed_groups / admin_users may enter (no implicit allow-all).
c.Authenticator.allow_all = False

# ---------------------------------------------------------------------------
# Spawner — local process, setuid to the real AD user
# ---------------------------------------------------------------------------
# Each user works inside their AD-linked /nhdfs storage.
NHDFS_ROOT = os.environ.get("NHDFS_ROOT", "/home")


class NhdfsSpawner(LocalProcessSpawner):
    """LocalProcessSpawner that homes each user in /nhdfs/<username>.

    The AD account's passwd home (e.g. /home/coreai) does not exist inside the
    container, and LocalProcessSpawner.user_env() would set HOME to that path
    -> the single-user server then can't create its config/runtime dirs and
    fails to start. Overriding HOME here (the authoritative place; it runs
    after the base user_env) puts those dirs in the user's writable /nhdfs.
    """

    def user_env(self, env):
        env = super().user_env(env)
        env["HOME"] = f"{NHDFS_ROOT}/{self.user.name}"
        return env


c.JupyterHub.spawner_class = NhdfsSpawner
c.Spawner.cmd = ["/opt/venvs/hub/bin/jupyterhub-singleuser"]
c.Spawner.default_url = "/lab"
c.Spawner.start_timeout = 180
c.Spawner.http_timeout = 120
c.Spawner.notebook_dir = NHDFS_ROOT + "/{username}"

# Base environment for the single-user server (hub venv + system tools on PATH).
c.Spawner.environment = {
    "PATH": "/opt/venvs/hub/bin:/usr/local/bin:/usr/bin:/bin",
}


def pre_spawn_hook(spawner):
    """Ensure the user's /nhdfs home exists (best-effort under NFS root_squash)."""
    import pwd

    username = spawner.user.name
    home = f"{NHDFS_ROOT}/{username}"
    try:
        pw = pwd.getpwnam(username)
    except KeyError:
        spawner.log.error("User %s is not resolvable via NSS/SSSD", username)
        return
    if not os.path.isdir(home):
        try:
            os.makedirs(home, exist_ok=True)
            os.chown(home, pw.pw_uid, pw.pw_gid)
            os.chmod(home, 0o700)
        except OSError as e:
            spawner.log.warning("Could not provision %s: %s", home, e)


c.Spawner.pre_spawn_hook = pre_spawn_hook

# ---------------------------------------------------------------------------
# Idle culling — reclaim GPU/RAM from servers idle > 24h
# ---------------------------------------------------------------------------
c.JupyterHub.services = [
    {
        "name": "idle-culler",
        "command": [
            "/opt/venvs/hub/bin/python",
            "-m",
            "jupyterhub_idle_culler",
            "--timeout=86400",
        ],
    }
]
c.JupyterHub.load_roles = [
    {
        "name": "idle-culler",
        "services": ["idle-culler"],
        "scopes": ["list:users", "read:users:activity", "delete:servers"],
    }
]

c.JupyterHub.shutdown_on_logout = False
