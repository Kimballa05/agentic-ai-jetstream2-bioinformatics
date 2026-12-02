# TLJH DockerSpawner config for the agentic-ai-jetstream2-bioinformatics image.
# Install with:
#   sudo install -m 0644 tljh/docker.py /opt/tljh/config/jupyterhub_config.d/docker.py
# Requires: TLJH installed, dockerspawner in the hub env
#   (sudo /opt/tljh/hub/bin/python3 -m pip install dockerspawner),
#   and the image pulled (or public so the daemon can pull it):
#   sudo docker pull ghcr.io/kimballa05/agentic-ai-jetstream2-bioinformatics:latest
import os
import subprocess

from dockerspawner import DockerSpawner

CUSTOM_IMAGE = "ghcr.io/kimballa05/agentic-ai-jetstream2-bioinformatics:latest"


def docker0_ip():
    """Return the host IP address reachable from Docker bridge containers."""
    try:
        output = subprocess.check_output(
            ["ip", "-4", "addr", "show", "docker0"],
            text=True,
        )
        for line in output.splitlines():
            line = line.strip()
            if line.startswith("inet "):
                return line.split()[1].split("/")[0]
    except Exception:
        pass

    return "172.17.0.1"


c.JupyterHub.spawner_class = DockerSpawner
c.DockerSpawner.image = CUSTOM_IMAGE
# repo2docker images default CMD to a plain `jupyter notebook` server, which
# ignores the hub's /user/<name> base URL; launch the hub-aware server instead.
c.DockerSpawner.cmd = ["jupyterhub-singleuser"]
c.DockerSpawner.default_url = "/lab"
c.DockerSpawner.remove = True
# Open JupyterLab at the image root so the repo's notebooks and scripts are
# visible; user-created files persist in the jupyterhub-user-<name> volume.
c.DockerSpawner.notebook_dir = "/home/jovyan"
c.DockerSpawner.volumes = {"jupyterhub-user-{username}": "/home/jovyan/work"}

# OpenCode LiteLLM backend (see postBuild / opencode/): read from the hub
# process environment, e.g. via `sudo systemctl edit jupyterhub` with
#   [Service]
#   Environment=LITELLM_BASE_URL=https://your-litellm:4000/v1
#   Environment=LITELLM_API_KEY=sk-...
c.DockerSpawner.environment = {
    "JUPYTERHUB_DEFAULT_URL": "/lab",
    "LITELLM_BASE_URL": os.environ.get("LITELLM_BASE_URL", "http://127.0.0.1:4000/v1"),
    "LITELLM_API_KEY": os.environ.get("LITELLM_API_KEY", ""),
}

# Let Docker containers reach the Hub running on the host via docker0.
c.JupyterHub.hub_ip = docker0_ip()
