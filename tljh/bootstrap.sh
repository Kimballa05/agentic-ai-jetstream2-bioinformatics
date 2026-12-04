#!/usr/bin/env bash
# One-shot bootstrap for a fresh Jetstream2 Ubuntu instance.
# Makes any new VM identical to the last one: docker, TLJH, DockerSpawner,
# the workshop spawner config, HTTPS, and the OpenCode LiteLLM backend.
#
# Usage (from a clone of this repo, as root):
#   sudo bash tljh/bootstrap.sh
#
# Secrets: read in this order (first hit wins)
#   1. LITELLM_BASE_URL / LITELLM_API_KEY environment variables
#   2. $SECRETS_DIR/litellm.env  on the persistent JS2 volume (survives
#      instance idle-shutdown; mount it before running this script)
#   3. interactive prompt
#
# Optional env: TLJH_ADMIN_USER, TLJH_ADMIN_PASSWORD, TLS_DOMAIN, TLS_EMAIL
set -euo pipefail

REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
SECRETS_DIR=${SECRETS_DIR:-/mnt/tljh-secrets}
IMAGE="ghcr.io/kimballa05/agentic-ai-jetstream2-bioinformatics:latest"

# --- 1. docker -------------------------------------------------------------
apt-get update -qq
apt-get install -y -qq docker.io tmux >/dev/null
systemctl enable --now docker

# --- 2. LiteLLM backend ----------------------------------------------------
read_secret() {
    local f="$SECRETS_DIR/litellm.env" k="$1" v="${!2:-}"
    if [ -z "$v" ] && [ -r "$f" ]; then
        v=$(grep -oP "^${k}=\K.*" "$f" || true)
    fi
    if [ -z "$v" ]; then
        read -rp "Enter ${k}: " v
    fi
    echo "$v"
}
LITELLM_BASE_URL=$(read_secret LITELLM_BASE_URL LITELLM_BASE_URL)
LITELLM_API_KEY=$(read_secret LITELLM_API_KEY LITELLM_API_KEY)

mkdir -p /etc/systemd/system/jupyterhub.service.d
cat > /etc/systemd/system/jupyterhub.service.d/litellm.conf <<EOF
[Service]
Environment=LITELLM_BASE_URL=${LITELLM_BASE_URL}
Environment=LITELLM_API_KEY=${LITELLM_API_KEY}
EOF

# --- 3. TLJH ----------------------------------------------------------------
if [ ! -d /opt/tljh ]; then
    : "${TLJH_ADMIN_USER:?Set TLJH_ADMIN_USER}"
    : "${TLJH_ADMIN_PASSWORD:?Set TLJH_ADMIN_PASSWORD}"
    curl -L https://tljh.jupyter.org/bootstrap.py \
        | python3 - --admin "${TLJH_ADMIN_USER}:${TLJH_ADMIN_PASSWORD}"
fi

# --- 4. DockerSpawner + spawner config ---------------------------------------
/opt/tljh/hub/bin/python3 -m pip install -q dockerspawner
install -m 0644 "${REPO_DIR}/tljh/docker.py" \
    /opt/tljh/config/jupyterhub_config.d/docker.py

# --- 5. image ----------------------------------------------------------------
docker pull "$IMAGE"

# --- 6. HTTPS (skipped unless TLS_DOMAIN set) ---------------------------------
if [ -n "${TLS_DOMAIN:-}" ]; then
    tljh-config set https.enabled true
    tljh-config set https.letsencrypt.email "${TLS_EMAIL:?Set TLS_EMAIL with TLS_DOMAIN}"
    tljh-config add-item https.letsencrypt.domains "$TLS_DOMAIN"
fi

# --- 7. up -------------------------------------------------------------------
systemctl daemon-reload
tljh-config reload hub
docker ps -q --filter "name=jupyter-" | xargs -r docker stop

echo
echo "Bootstrap complete. OpenCode backend: ${LITELLM_BASE_URL}"
echo "Users get a fresh container on next login."
