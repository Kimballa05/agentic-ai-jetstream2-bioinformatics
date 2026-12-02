#!/usr/bin/env bash
# Update the TLJH instance to this repo's latest image + spawner config.
# Run from the repo checkout: sudo bash tljh/update.sh
set -euo pipefail

IMAGE="ghcr.io/kimballa05/agentic-ai-jetstream2-bioinformatics:latest"
CONFIG=/opt/tljh/config/jupyterhub_config.d/docker.py
DROPIN=/etc/systemd/system/jupyterhub.service.d/litellm.conf

# 1. LiteLLM backend for OpenCode. Empty answer keeps the current values.
read -rp "LiteLLM base URL [https://your-litellm:4000/v1]: " LITELLM_BASE_URL
LITELLM_BASE_URL=${LITELLM_BASE_URL:-https://your-litellm:4000/v1}
EXISTING_KEY=$(grep -oP '^Environment=LITELLM_API_KEY=\K.*' "$DROPIN" 2>/dev/null || true)
read -rsp "LiteLLM API key (hidden, Enter keeps existing): " LITELLM_API_KEY
echo
LITELLM_API_KEY=${LITELLM_API_KEY:-$EXISTING_KEY}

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

# 4. Restart the hub so it picks up the drop-in and spawner config
sudo systemctl daemon-reload
sudo tljh-config reload hub

# 5. Recreate running user containers from the new image
sudo docker ps -q --filter "name=jupyter-" | xargs -r sudo docker stop

echo
echo "Done. Running servers were stopped; users get the new image on next login."
sudo journalctl -u jupyterhub -n 5 --no-pager
