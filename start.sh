#!/bin/sh
set -eu
if ! mkdir -p /data/input /data/output /data/user /data/models || [ ! -w /data/user ]; then
    echo "Make /data and its subdirectories writable by UID 568." >&2
    exit 1
fi
exec python main.py --listen 0.0.0.0 --port 8188 --base-directory /data \
    --temp-directory /tmp/comfy --offline --disable-all-custom-nodes \
    --use-pytorch-cross-attention --disable-dynamic-vram --disable-smart-memory \
    --fp32-vae --preview-method none "$@"
