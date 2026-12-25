#!/usr/bin/env bash
set -euo pipefail
image=${1:-truenas-comfyui:local}
device=()
args=(--cpu)
if [[ ${2:-} == --gpu ]]; then
  device=(--gpus all)
  args=()
fi
cache=$(mktemp -d)
container=
cleanup() {
  if [[ -n "$container" ]]; then
    docker logs --tail 40 "$container" || true
    docker rm -fv "$container" >/dev/null
  fi
  rm -rf -- "$cache"
}
trap cleanup EXIT
chmod 755 "$cache"
mkdir -p "$cache"/{diffusion_models,text_encoders,vae}
# Mock the read-only Jupiter model tree without downloading weights.
touch "$cache/diffusion_models/flux3-image-klein-int8-convrot.safetensors"
touch "$cache/text_encoders/qwen3vl_4b_int8_convrot.safetensors"
touch "$cache/vae/flux2-vae.safetensors"

touch "$cache/diffusion_models/qwen-image-edit-2511-uncensored-Q4_K_M.gguf"
touch "$cache/text_encoders/Qwen2.5-VL-7B-Instruct-q4_0.gguf"
touch "$cache/text_encoders/Qwen2.5-VL-7B-Instruct-mmproj-f16.gguf"
touch "$cache/vae/qwen_image_vae.safetensors"

container=$(docker run -d --network none --cap-drop ALL --security-opt no-new-privileges \
  --sysctl net.ipv4.ip_unprivileged_port_start=80 \
  --tmpfs /data:uid=568,gid=568,mode=0700 \
  --mount "type=bind,src=$cache,dst=/data/models,readonly" "${device[@]}" "$image" "${args[@]}")
for _ in {1..90}; do
  state=$(docker inspect --format '{{.State.Status}}:{{.State.Health.Status}}' "$container")
  [[ "$state" = running:healthy ]] && break
  [[ "$state" = running:starting ]] || exit 1
  sleep 2
done
[[ "$state" = running:healthy ]]
# The patched quant_ops.py must leave comfy-kitchen's CUDA backend enabled.
if docker logs "$container" 2>&1 | grep -qF "cu130 or higher"; then
  echo "ComfyUI disabled the comfy-kitchen CUDA backend" >&2
  exit 1
fi
docker exec -i "$container" python -c '
import json, os, sys, time, urllib.request
from PIL import Image
import torch
assert "sm_75" in torch._C._cuda_getArchFlags().split()
# comfy-kitchen must be the local CUDA 12.8 build, which driver 570 can run:
# it carries the cuBLASLt 12 patch and none of the CUDA 13 paths of the PyPI wheel.
from comfy_kitchen.backends import cuda as ck_cuda
assert ck_cuda._EXT_AVAILABLE, ck_cuda._EXT_ERROR
ck_so = open(ck_cuda._module_path, "rb").read()
assert b"libcublasLt.so.12" in ck_so and b"cuda-13" not in ck_so
assert "cuda_version < (12, 8)" in open("comfy/quant_ops.py").read()
def get(route):
    with urllib.request.urlopen("http://127.0.0.1:80/" + route, timeout=20) as r:
        return r.read()
assert os.getuid() == 568
assert os.statvfs("/data/models").f_flag & os.ST_RDONLY
assert all(os.access(p, os.W_OK) for p in ("/data", "/data/input", "/data/user"))
assert b"<html" in get("")
nodes = json.loads(get("object_info"))
for node in (n for graph in json.load(sys.stdin) for n in graph.values()):
    name = node["class_type"]
    assert name in nodes, name
    for key, spec in nodes[name]["input"]["required"].items():
        assert key in node["inputs"], (name, key)
        if key in ("unet_name", "clip_name", "vae_name", "type"):
            choices = spec[0] if isinstance(spec[0], list) else spec[1]["options"]
            assert node["inputs"][key] in choices, (name, key, choices)
print("ComfyUI frontend, data paths, workflow nodes and Klein/GGUF model discovery passed")
if not torch.cuda.is_available():
    graph = {
        "1": {"class_type": "EmptyImage", "inputs": {"width": 64, "height": 64, "batch_size": 1, "color": 0x123456}},
        "2": {"class_type": "SaveImage", "inputs": {"images": ["1", 0], "filename_prefix": "Smoke"}}
    }
    body = json.dumps({"prompt": graph}).encode()
    req = urllib.request.Request("http://127.0.0.1:80/prompt", data=body, headers={"Content-Type":"application/json"})
    with urllib.request.urlopen(req, timeout=15) as r:
        pid = json.load(r)["prompt_id"]
    for _ in range(60):
        result = json.loads(get("history/"+pid)).get(pid)
        if result:
            break
        time.sleep(0.5)
    assert result and result["status"]["status_str"] == "success", result
    filename = result["outputs"]["2"]["images"][0]["filename"]
    with Image.open("/data/output/"+filename) as image:
        assert image.size == (64,64)
        image.verify()
    print("CPU queue and PNG write passed")
' < <(printf '['; cat workflows/klein-api.json; printf ','; cat workflows/qwen-edit-api.json; printf ']')
if [[ ${2:-} == --gpu ]]; then
  docker exec "$container" python -c '
import torch
print(torch.cuda.get_device_name())
a = torch.ones((64,64), device="cuda")
assert (a @ a).eq(64).all().item()
print("CUDA matrix multiply passed")
'
fi
