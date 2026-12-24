#!/usr/bin/env bash
set -euo pipefail
mkdir -p /data/custom_nodes
ln -sfn /opt/loader /data/custom_nodes/ComfyUI-GGUF-Loader
# The automatic policy fits the encoder on the 2080 Ti and offloads the
# transformer as needed. Keep --lowvram available for the CPU comparison.
args=()
case ${1:-} in
  --cpu|--lowvram) args=("$1") ;;
  "") ;;
  *) echo "Expected --cpu, --lowvram or no argument" >&2; exit 2 ;;
esac
python main.py --listen 127.0.0.1 --port 80 --base-directory /data \
  --temp-directory /tmp/comfy --offline --disable-all-custom-nodes \
  --whitelist-custom-nodes ComfyUI-GGUF-Loader "${args[@]}" \
  --use-pytorch-cross-attention --disable-dynamic-vram --disable-smart-memory \
  --fp32-vae --preview-method none &
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT
for _ in {1..90}; do
  kill -0 "$server"
  if python -c 'import urllib.request; urllib.request.urlopen("http://127.0.0.1:80/system_stats", timeout=2)' 2>/dev/null; then
    if [[ ${1:-} == --cpu ]]; then
      python -c '
import json, urllib.request
nodes = json.load(urllib.request.urlopen("http://127.0.0.1:80/object_info"))
for node in json.load(open("/tmp/qwen.json")).values():
    required = nodes[node["class_type"]]["input"]["required"]
    assert not required.keys() - node["inputs"].keys(), node
print("All Qwen nodes registered")'
    else
      result=0
      python -u /opt/qwen.py || result=$?
      echo "Peak cgroup bytes: $(cat /sys/fs/cgroup/memory.peak)"
      cat /sys/fs/cgroup/memory.events
      exit "$result"
    fi
    exit 0
  fi
  sleep 2
done
exit 1
