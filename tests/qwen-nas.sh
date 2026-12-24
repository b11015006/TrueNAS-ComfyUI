#!/usr/bin/env bash
# Run from the repository root on a Docker host with the NAS GPU.
set -euo pipefail
: "${LOADER_SHA:?Set LOADER_SHA to a reviewed ComfyUI-GGUF-Loader commit}"
[[ $LOADER_SHA =~ ^[a-f0-9]{40}$ ]] || { echo "Expected a full commit SHA" >&2; exit 2; }
base=${BASE_IMAGE:-truenas-comfyui:local}
models=${QWEN_MODELS:-/mnt/pool1/Jupiter/huggingface/models/qwen-test/split}
for file in diffusion_models/qwen-image-edit-2511-uncensored-Q4_K_M.gguf \
            text_encoders/Qwen2.5-VL-7B-Instruct-{q4_0,mmproj-f16}.gguf \
            vae/qwen_image_vae.safetensors; do
  [[ -s "$models/$file" ]] || { echo "Missing $models/$file" >&2; exit 1; }
done
docker image inspect "$base" >/dev/null
docker build --build-arg BASE="$base" --build-arg LOADER_SHA="$LOADER_SHA" \
  -t "comfy-qwen-test:$LOADER_SHA" - <<'DOCKER'
# syntax=docker/dockerfile:1
ARG BASE
FROM ${BASE}
ARG LOADER_SHA
USER root
ADD https://github.com/ChrisColeTech/ComfyUI-GGUF-Loader.git#${LOADER_SHA} /opt/loader
RUN python -m pip install --no-cache-dir --break-system-packages 'gguf>=0.13.0' sentencepiece protobuf
USER 568:568
WORKDIR /opt/ComfyUI
DOCKER

results=$(mktemp -d ./output-qwen.XXXXXXXX)
echo "Test artifacts: $results"
container=
cleanup() {
  if [[ -n "$container" ]]; then
    docker inspect --format '{{json .State}}' "$container" > "$results/state.json" || true
    docker logs "$container" > "$results/server.log" 2>&1 || true
    docker exec "$container" cat /sys/fs/cgroup/memory.peak > "$results/peak-bytes" || true
    docker cp "$container:/data/output/." "$results/" || true
    docker rm -fv "$container" >/dev/null || true
  fi
}
trap cleanup EXIT
container=$(docker run -d --network none --gpus all --cap-drop ALL \
  --security-opt no-new-privileges --sysctl net.ipv4.ip_unprivileged_port_start=80 \
  --memory 20g --memory-swap 20g --oom-score-adj 1000 \
  --tmpfs /data:uid=568,gid=568,mode=0700 \
  --mount "type=bind,src=$models,dst=/data/models,readonly" \
  --mount "type=bind,src=$PWD/workflows/qwen-edit-api.json,dst=/tmp/qwen.json,readonly" \
  --entrypoint sh "comfy-qwen-test:$LOADER_SHA" -ec '
    mkdir -p /data/custom_nodes
    ln -s /opt/loader /data/custom_nodes/ComfyUI-GGUF-Loader
    exec python main.py --listen 127.0.0.1 --port 80 --base-directory /data \
      --temp-directory /tmp/comfy --offline --disable-all-custom-nodes \
      --whitelist-custom-nodes ComfyUI-GGUF-Loader --lowvram \
      --use-pytorch-cross-attention --disable-dynamic-vram --disable-smart-memory \
      --fp32-vae --preview-method none
  ')
for _ in {1..90}; do
  [[ $(docker inspect --format '{{.State.Running}}' "$container") == true ]] || exit 1
  if docker exec "$container" python -c 'import urllib.request; urllib.request.urlopen("http://127.0.0.1:80/system_stats", timeout=2)' 2>/dev/null; then
    docker exec -i "$container" python -u - < tests/qwen.py | tee "$results/client.log"
    exit 0
  fi
  sleep 2
done
echo "ComfyUI startup timed out" >&2
exit 1
