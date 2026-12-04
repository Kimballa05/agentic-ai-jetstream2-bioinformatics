# Deploy the workshop on a TLJH instance

Runs The Littlest JupyterHub (TLJH) on a Jetstream2 instance and spawns each
user's JupyterLab from this repo's image,
`ghcr.io/kimballa05/agentic-ai-jetstream2-bioinformatics:latest`, built by
repo2docker-action from `environment.yml`. Adapted from the
[Jetstream2 TLJH tutorial](https://gitlab.com/jetstream-cloud/jetstream2/eot/tutorials/tljh-tutorial).

## Prerequisites

- Jetstream2 instance: Ubuntu 22.04/24.04, `m3.medium` or larger, floating IP,
  security group open on **22** and **443**.
- The image exists on GHCR: PR #3 merged, the "Build container image" workflow
  finished green.
- The GHCR package is public: GitHub → repo → Packages → package → Package
  settings → Change visibility → Public (otherwise the instance must
  `docker login ghcr.io` before pulling).

## 1. Install TLJH

Run inside `tmux` so a dropped SSH session does not kill the install:

```bash
sudo apt-get update && sudo apt-get install -y docker.io
tmux new -s tljh
```

```bash
read -p "Enter admin username: " ADMIN_USER
read -sp "Enter admin password: " ADMIN_PASSWORD
curl -L https://tljh.jupyter.org/bootstrap.py \
  | sudo python3 - \
    --show-progress-page \
    --admin "${ADMIN_USER}:${ADMIN_PASSWORD}"
```

## 2. Spawn the workshop image with DockerSpawner

```bash
git clone https://github.com/Kimballa05/agentic-ai-jetstream2-bioinformatics.git
cd agentic-ai-jetstream2-bioinformatics

sudo /opt/tljh/hub/bin/python3 -m pip install dockerspawner

sudo install -m 0644 tljh/docker.py /opt/tljh/config/jupyterhub_config.d/docker.py
sudo tljh-config reload hub
```

`tljh/docker.py` runs `jupyterhub-singleuser` from the image (repo2docker's
default CMD is a plain `jupyter notebook` server that ignores the hub's base
URL), opens JupyterLab at `/home/jovyan` so the repo's notebooks are visible,
and mounts a persistent `jupyterhub-user-<name>` docker volume at
`/home/jovyan/work`.

## 3. Configure HTTPS

Jetstream2 gives every floating IP a public DNS name — find it in the
Jetstream2 dashboard (instance → Public Address), not with `dig -x` from
inside the instance (that returns the internal `js2local` name).

```bash
read -p "Enter Let's Encrypt email: " HTTPS_LETSENCRYPT_EMAIL
read -p "Enter public DNS (e.g. connor-testing.proj.allocation.projects.jetstream-cloud.org): " HTTPS_TLS_DOMAIN
sudo tljh-config set https.enabled true
sudo tljh-config set https.letsencrypt.email "${HTTPS_LETSENCRYPT_EMAIL}"
sudo tljh-config add-item https.letsencrypt.domains "${HTTPS_TLS_DOMAIN}"
sudo tljh-config reload proxy
sudo tljh-config reload hub
```

A transient `Hub not ready: (HTTP status 404)` during reload is expected; the
next line should say `Hub reload with new configuration complete`.

## 4. Configure OpenCode's LiteLLM backend

The image ships [OpenCode](https://opencode.ai) with the
`opencode-plugin-litellm` plugin (port of the
[Jetstream2 OpenCode image](https://gitlab.com/jetstream-cloud/jetstream2/eot/hubs/imgs/-/blob/main/opencode/README.md);
see `postBuild` and `opencode/opencode.jsonc`). Models come from a LiteLLM
proxy, set on the instance as hub environment variables:

```bash
sudo systemctl edit jupyterhub
```

Add, then `sudo tljh-config reload hub`:

```ini
[Service]
Environment=LITELLM_BASE_URL=https://your-litellm-host:4000/v1
Environment=LITELLM_API_KEY=sk-your-litellm-key
```

`tljh/docker.py` forwards both to every spawned container (default
`LITELLM_BASE_URL` is `http://127.0.0.1:4000/v1`).

Users reach OpenCode from the **OpenCode** launcher in JupyterLab, or directly
at `https://<your-domain>/user/<name>/proxy/7681/`. The TUI runs in a tmux
session, so a browser reload reattaches instead of losing the session. Pick a
model with `/models`.

## 5. Add workshop users

Log in as admin → **Control Panel → Admin → Add Users**. Each user gets a
container on first login. User files in `/home/jovyan/work` persist in their
docker volume; files outside `work/` reset to the image on restart.

## 6. Verify

```bash
sudo journalctl -u jupyterhub -n 40 --no-pager | grep Spawner
# expect: Using Spawner: dockerspawner.dockerspawner.DockerSpawner
```

Log in, open a notebook, run `import sklearn, pandas`, and in a terminal run
`which seqkit fastqc fastp multiqc` — the bioinformatics tools are on PATH.
Open OpenCode from the launcher and run `/models` — the LiteLLM models list.

# Recreating instances (idle shutdown)

Jetstream2 idle-shutdown deletes the VM: TLJH config, cert state and the
LiteLLM drop-in all vanish. Two assets survive outside the VM — the repo
(all config) and a persistent JS2 **volume** (the LiteLLM key).

## One-time: create the secrets volume

1. Jetstream2 dashboard → Volumes → create a 1 GB volume, attach to the
   instance.
2. On the instance (first time only):

   ```bash
   sudo mkfs.ext4 /dev/vdb          # only if the volume is brand new
   sudo mkdir -p /mnt/tljh-secrets
   echo '/dev/vdb /mnt/tljh-secrets ext4 defaults,nofail 0 2' | sudo tee -a /etc/fstab
   sudo mount /mnt/tljh-secrets
   sudo tee /mnt/tljh-secrets/litellm.env <<EOF
   LITELLM_BASE_URL=https://your-litellm:4000/v1
   LITELLM_API_KEY=sk-your-key
   EOF
   ```

The same volume reattaches to every new instance; the key is never in the
repo or a shared image.

## A new instance from scratch

```bash
git clone https://github.com/Kimballa05/agentic-ai-jetstream2-bioinformatics.git
cd agentic-ai-jetstream2-bioinformatics
sudo LITELLM_BASE_URL=... LITELLM_API_KEY=... \
     TLJH_ADMIN_USER=admin TLJH_ADMIN_PASSWORD=... \
     bash tljh/bootstrap.sh
```

Secrets come from the volume automatically if it is mounted; env vars or the
interactive prompt are fallbacks. Add `TLS_DOMAIN=... TLS_EMAIL=...` to also
configure HTTPS.

## Faster: snapshot

After one good bootstrap, take a JS2 snapshot of the instance. New instances
launched from the snapshot need only: attach the volume →
`sudo bash tljh/update.sh`. The API link and key are picked up from the
volume — no re-entry, no repo reconfig.

# Reloading with new changes

Three distinct change types, each with its own reload path:

## The image changed (environment.yml, notebooks, postBuild)

1. Push to the repo — the "Build container image" workflow rebuilds and
   pushes `:latest` plus a SHA tag to GHCR.
2. Pull the new image on the instance (docker does not refresh `:latest`
   automatically):

   ```bash
   sudo docker pull ghcr.io/kimballa05/agentic-ai-jetstream2-bioinformatics:latest
   ```

3. Restart each running server so it recreates its container from the new
   image:

   ```bash
   sudo docker stop jupyter-<username>
   ```

   (`remove = True` deletes the stopped container; the next login spawns a
   fresh one. Anything outside `/home/jovyan/work` resets to the new image.)

## The spawner config changed (tljh/docker.py)

```bash
git pull
sudo install -m 0644 tljh/docker.py /opt/tljh/config/jupyterhub_config.d/docker.py
sudo tljh-config reload hub
sudo docker stop jupyter-<username>   # users respawn with the new config
```

## TLJH itself changed (users, HTTPS, limits)

```bash
sudo tljh-config reload hub     # hub config
sudo tljh-config reload proxy   # proxy / TLS config
```

If the hub is stuck, check `sudo journalctl -u jupyterhub -n 60 --no-pager`
and container logs with `sudo docker logs jupyter-<username> --tail 50`.
