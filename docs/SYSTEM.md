# How this system works

Aim: read this and you can make small changes yourself. Three ideas explain
everything:

1. **The image is your environment, frozen.** Everything users get at spawn —
   packages, notebooks, binaries, configs — is baked into a Docker image by
   GitHub Actions from this repo.
2. **The hub is a door, the spawner is a pair of hands.** A user logs into
   JupyterHub; DockerSpawner starts a container from that image for them;
   a proxy routes their browser to it.
3. **State lives in three places** with different lifetimes: the *image*
   (rebuilt on push), the *user volume* (persists per user), and the *VM*
   (disposable). Knowing where a file lives tells you whether a change
   survives.

```text
git push → Actions (repo2docker) → ghcr.io/kimballa05/agentic-ai-...:latest
                                        │
Jetstream2 VM:  TLJH hub ── DockerSpawner ──► container per user
                   │                             ├─ JupyterLab (:8888)
                   └─ traefik (TLS :443)         └─ ttyd+OpenCode (:7681)
                         └─ routes /user/<name>/ → container
```

## 1. Build stage — repo → image

A push to `main` runs `.github/workflows/setup.yml`, which calls
`jupyterhub/repo2docker-action`. That wraps `jupyter-repo2docker`, which
scans the repo root for exactly one environment config, in this priority:

`Dockerfile` > `binder/` > `environment.yml` > `requirements.txt` > plain pip

Ours uses **`environment.yml`** (the conda stack). Channel order matters:
`bioconda` before `conda-forge`, plus `nodefaults` — most bio tools
(seqkit, fastqc, fastp, multiqc, quast) exist only on bioconda.

After conda install, repo2docker runs **`postBuild`** as user `jovyan`.
That's where everything not expressible as conda packages happens today:

- installs the OpenCode CLI (`npm config set prefix ~/.local`)
- installs ttyd (static web-terminal binary)
- writes `start-opencode` (tmux wrapper that seeds the shared config)
- bakes the master OpenCode config (`~/.local/share/opencode.master.jsonc`)
- symlinks per-user OpenCode state into the persistent volume
- writes `~/.jupyter/jupyter_server_config.py` (the proxy + default URL)

The result is pushed to GHCR tagged `:latest` **and** `:<git-sha>` — the SHA
tag is your rollback: change `CUSTOM_IMAGE` in `tljh/docker.py` to pin it.

Workflow facts that matter: the job needs `permissions: packages: write`
(GitHub's token is read-only by default), the image name must be lowercase
with the owner prefix, and the `if: github.repository_owner == 'Kimballa05'`
guard keeps fork runners from trying (and failing) to push.

## 2. Spawn stage — login → container

On the VM, TLJH runs three services: `traefik` (TLS terminator on 443),
`configurable-http-proxy` (URL routing), and `jupyterhub` (auth + spawn).
Login uses Linux accounts; admins are set at bootstrap.

For each login, **DockerSpawner** (configured by `tljh/docker.py`, installed
to `/opt/tljh/config/jupyterhub_config.d/`) starts a container:

- image: `CUSTOM_IMAGE`
- command: `jupyterhub-singleuser` — **not** the image's default CMD.
  repo2docker images default to plain `jupyter notebook`, which ignores the
  hub's URL prefix; overriding the command is why spawns work at all.
- working dir: `/home/jovyan` (so the repo's notebooks are visible), with a
  named docker volume `jupyterhub-user-<name>` mounted at
  `/home/jovyan/work` for persistent user files
- env: `LITELLM_BASE_URL`, `LITELLM_API_KEY` (from the hub's systemd
  environment), `JUPYTERHUB_DEFAULT_URL`
- `remove = true`: the container is deleted when stopped — user state must
  therefore live in the volume or be baked in the image

The container's server registers itself back with the proxy, and the browser
lands on `/user/<name>/`. If you see the hub's 404 page after spawn, the
route registration is the suspect — usually the server inside is not
`jupyterhub-singleuser`.

## 3. URLs and what serves them

| URL | Served by |
|---|---|
| `/hub/...` | the hub itself (login, admin, control panel) |
| `/user/<name>/...` | the user's container (JupyterLab) |
| `/user/<name>/proxy/7681/` | ttyd → tmux → OpenCode inside the container |
| `/user/<name>/proxy/7681/` | jupyter-server-proxy launcher (the OpenCode tile) |

Path prefixes are load-bearing: anything inside the container must live
under `/user/<name>/`, which is why `base_url`/`default_url` config exists.

## 4. OpenCode inside the container

Three layers, deliberately:

1. **Binary** `~/.local/bin/opencode` (image layer).
2. **Shared config** `~/.config/opencode/opencode.jsonc` — re-seeded from the
   baked master at every terminal start, so every server runs the same
   LiteLLM plugin setup. Edit the master (in `postBuild`, from
   `opencode/opencode.jsonc`) to change it for everyone.
3. **Per-user state** — `/connect` logins land in
   `~/.local/share/opencode/auth.json`, plugin cache in `~/.cache/opencode`.
   Both are symlinks into `work/.opencode/`, so they survive respawns.

First OpenCode launch runs a one-time npm plugin install (~1 min); tmux
reattaches instantly afterwards. Models come from LiteLLM via the
`LITELLM_*` env vars; `/models` lists them.

## 5. Where state lives (and what dies)

| State | Location | Survives respawn? | Survives instance shutdown? |
|---|---|---|---|
| packages, binaries, master config, notebooks | image | yes | yes (GHCR) |
| user files, OpenCode logins + cache | `jupyterhub-user-<name>` volume | yes | yes (docker volume) |
| hub users, TLS certs, LiteLLM env | VM (`/opt/tljh`, `/etc/systemd/...`) | — | **no** |
| LiteLLM key (source of truth) | JS2 volume mounted at `/mnt/tljh-secrets` | — | yes |

Recovery for a dead VM: launch fresh (or from snapshot) → attach the secrets
volume → `sudo bash tljh/bootstrap.sh`. Nothing else to redo; user volumes
must be recreated empty (workshop files are in the image; user scratch is
expected to be disposable).

## 6. Recipes for common tweaks

**Add a conda package** — edit `environment.yml`, push, wait for green,
`sudo bash tljh/update.sh` on the instance.

**Add a notebook / file users should see** — put it at the repo root (or a
subdir). It lands in the image; appears at `/home/jovyan/...`.

**Change OpenCode for everyone** — edit `opencode/opencode.jsonc`, push,
rebuild, update. (The seeded copy is refreshed at each terminal start.)

**Change the default landing page** — `tljh/docker.py`:
`c.DockerSpawner.default_url` (currently `/lab`). Reinstall + reload.

**Give containers a memory limit** — add to `tljh/docker.py`:
`c.DockerSpawner.mem_limit = "4G"` (or `cpu_limit = 2.0`).

**Pin a known-good image** — set `CUSTOM_IMAGE` to the SHA tag instead of
`:latest`.

**Add admins / users** — Control Panel → Admin on the hub, or
`sudo tljh-config add-item users.admin <name>`.

**Idle timeout** — TLJH culls idle servers by default;
`sudo tljh-config set idle_timeout <seconds>`.

**Second proxied web app** — add another entry to the
`c.ServerProxy.servers` dict in `postBuild` (copy the `opencode` block).

After any `tljh/docker.py` change: reinstall the file, reload hub, stop the
running containers. After any image change: `update.sh` handles it.

## 7. Debugging map

| Symptom | Look at |
|---|---|
| 404 after spawn | `sudo docker logs jupyter-<user>` — is singleuser running? |
| Spawn fails / hangs | `sudo journalctl -u jupyterhub -n 60 --no-pager` |
| Image pull denied | GHCR package visibility; `sudo docker pull` manually |
| Blank OpenCode / terminal dies | `sudo docker logs jupyter-<user>`; proxy timeout in postBuild |
| HTTPS cert errors | `sudo journalctl -u traefik -n 40 --no-pager`; domain list (`tljh-config show`) must not contain internal names |
| Everything slow | `free -h`, `nproc` — instance too small; resize |
| Hub not ready 404 during reload | transient, normal — wait for "reload complete" line |

## 8. The contribution loop

Fork → branch → edit → PR → merge → wait for the Actions run to go green →
on the instance `sudo bash tljh/update.sh`. Image changes ~15 min to build
(conda solve dominates); `tljh/docker.py` changes apply in seconds.
