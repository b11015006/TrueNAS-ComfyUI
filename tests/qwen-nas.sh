#!/usr/bin/env bash
# Run from the repository root on a Docker host with the NAS GPU.
set -euo pipefail
# Use the SHA from the successful Qwen GPU trial workflow.
: "${QWEN_COMMIT:?Set QWEN_COMMIT to the full GitHub Actions commit SHA}"
[[ $QWEN_COMMIT =~ ^[a-f0-9]{40}$ ]] || { echo "Expected a full commit SHA" >&2; exit 2; }
image=ghcr.io/b11015006/truenas-comfyui:qwen-$QWEN_COMMIT
models=${QWEN_MODELS:-/mnt/pool1/Jupiter/apps/qwen-2511-test}
for file in diffusion_models/qwen-image-edit-2511-uncensored-Q4_K_M.gguf \
            text_encoders/Qwen2.5-VL-7B-Instruct-{q4_0,mmproj-f16}.gguf \
            vae/qwen_image_vae.safetensors; do
  [[ -s "$models/$file" ]] || { echo "Missing $models/$file" >&2; exit 1; }
done
docker pull "$image"
results=$(mktemp -d ./output-qwen.XXXXXXXX)
echo "Test artifacts: $results"
container=$(docker create --network none --gpus all --cap-drop ALL \
  --security-opt no-new-privileges --sysctl net.ipv4.ip_unprivileged_port_start=80 \
  --memory 20g --memory-swap 20g --oom-score-adj 1000 \
  --mount "type=bind,src=$models,dst=/data/models,readonly" "$image")
cleanup() {
  docker inspect --format '{{json .State}}' "$container" > "$results/state.json" || true
  docker cp "$container:/data/output/." "$results/" || true
  docker rm -fv "$container" >/dev/null || true
}
trap cleanup EXIT
docker start -a "$container" 2>&1 | tee "$results/server.log"
[[ $(docker inspect --format '{{.State.ExitCode}}' "$container") == 0 ]]
