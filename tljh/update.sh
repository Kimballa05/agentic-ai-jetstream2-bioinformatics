#!/usr/bin/env bash
# Update the TLJH instance to this repo's latest image + spawner config.
# Run from the repo checkout: sudo bash tljh/update.sh
set -euo pipefail

IMAGE="ghcr.io/kimballa05/agentic-ai-jetstream2-bioinformatics:latest"
CONFIG=/opt/tljh/config/jupyterhub_config.d/docker.py
DROPIN=/etc/systemd/system/jupyterhub.service.d/litellm.conf

# 1. LiteLLM backend for OpenCode. Source order: persistent volume → existing
#    drop-in → empty answer keeps the current values.
SECRETS_DIR=${SECRETS_DIR:-/mnt/tljh-secrets}
read_litellm() {
    local k="$1"
    grep -oP "^${k}=\K.*" "$SECRETS_DIR/litellm.env" 2>/dev/null || true
}
LITELLM_BASE_URL=${LITELLM_BASE_URL:-$(read_litellm LITELLM_BASE_URL)}
read -rp "LiteLLM base URL [$LITELLM_BASE_URL]: " INPUT_URL
LITELLM_BASE_URL=${INPUT_URL:-$LITELLM_BASE_URL}
LITELLM_API_KEY=${LITELLM_API_KEY:-$(read_litellm LITELLM_API_KEY)}
EXISTING_KEY=$(grep -oP '^Environment=LITELLM_API_KEY=\K.*' "$DROPIN" 2>/dev/null || true)
LITELLM_API_KEY=${LITELLM_API_KEY:-$EXISTING_KEY}
read -rsp "LiteLLM API key (hidden, Enter keeps existing): " INPUT_KEY
echo
LITELLM_API_KEY=${INPUT_KEY:-$LITELLM_API_KEY}

sudo mkdir -p "$(dirname "$DROPIN")"
sudo tee "$DROPIN" >/dev/null <<EOF
[Service]
Environment=LITELLM_BASE_URL=${LITELLM_BASE_URL}
Environment=LITELLM_API_KEY=${LITELLM_API_KEY}
EOF

# 2. Spawner config (image name, jupyterhub-singleuser, volumes, env passthrough)
sudo install -m 0644 tljh/docker.py "$CONFIG"

# 3. Latest image
sudo docker pull "$IMAGE"

# The replaced image is dangling garbage in containerd's store and nothing
# GCs it (a few updates fill a 50G disk) — drop it here. Dangling only:
# tagged images (this one, guacamole) are kept.
sudo docker image prune -f

# 4. Restart the hub so it picks up the drop-in and spawner config
sudo systemctl daemon-reload
sudo tljh-config reload hub

# 5. Recreate running user containers from the new image
sudo docker ps -q --filter "name=jupyter-" | xargs -r sudo docker stop

echo
echo "Done. Running servers were stopped; users get the new image on next login."
sudo journalctl -u jupyterhub -n 5 --no-pager
