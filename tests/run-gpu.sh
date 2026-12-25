#!/usr/bin/env bash
# Run from the repository root. Arguments are passed to tests/inference.py.
set -euo pipefail
image=ghcr.io/b11015006/truenas-comfyui:${COMMIT:?Set COMMIT to the tested image SHA}
models=${MODELS:-/mnt/pool1/Jupiter/huggingface/models}
[[ -d "$models" ]] || { echo "Missing model directory: $models" >&2; exit 1; }
docker pull "$image"
mkdir -p output
results=$(mktemp -d output/gpu.XXXXXXXX)
echo "Results: $results"
container=$(docker run -d --network none --cap-drop ALL --security-opt no-new-privileges \
  --sysctl net.ipv4.ip_unprivileged_port_start=80 --gpus all \
  --memory 20g --memory-swap 20g --oom-score-adj 1000 \
  --mount "type=bind,src=$models,dst=/data/models,readonly" \
  --mount "type=bind,src=$PWD/tests,dst=/trial/tests,readonly" \
  --mount "type=bind,src=$PWD/workflows,dst=/trial/workflows,readonly" \
  "$image")
cleanup() {
  docker logs "$container" > "$results/server.log" 2>&1 || true
  docker inspect --format '{{json .State}}' "$container" > "$results/state.json" || true
  docker cp "$container:/tmp/trial-output/." "$results/" || true
  docker rm -fv "$container" >/dev/null || true
}
trap cleanup EXIT
for _ in {1..90}; do
  state=$(docker inspect --format '{{.State.Status}}:{{.State.Health.Status}}' "$container")
  [[ $state == running:healthy ]] && break
  [[ $state == running:starting ]] || exit 1
  sleep 2
done
[[ $state == running:healthy ]]
docker exec "$container" python /trial/tests/fixtures/circle.py create /tmp/circle.png
docker exec -w /trial "$container" python -u tests/inference.py "$@" --output /tmp/trial-output \
  2>&1 | tee "$results/client.log"
