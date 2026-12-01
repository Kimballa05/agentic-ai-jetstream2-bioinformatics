# TLJH DockerSpawner config for the workshop image

Runs each workshop user's server in a container from
`ghcr.io/kimballa05/agentic-ai-jetstream2-bioinformatics:latest` (the image
built by repo2docker-action from this repo's `environment.yml`).

On the Jetstream2 TLJH instance, after installing TLJH per the
[Jetstream2 TLJH tutorial](https://gitlab.com/jetstream-cloud/jetstream2/eot/tutorials/tljh-tutorial):

```bash
# DockerSpawner in the hub environment
sudo /opt/tljh/hub/bin/python3 -m pip install dockerspawner

# the image (only needed if the package is private)
sudo docker pull ghcr.io/kimballa05/agentic-ai-jetstream2-bioinformatics:latest

# activate the spawner config
sudo install -m 0644 tljh/docker.py /opt/tljh/config/jupyterhub_config.d/docker.py
sudo tljh-config reload hub
```

Verify: `sudo journalctl -u jupyterhub -n 40 --no-pager` shows
`Using Spawner: dockerspawner.dockerspawner.DockerSpawner`, and logging in
spawns a JupyterLab with the bioinformatics environment.

The package defaults to private; make it public in
GitHub → Packages → package settings → Change visibility, or keep the
`docker pull` step above.
