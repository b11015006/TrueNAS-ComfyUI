# TrueNAS ComfyUI

Build ComfyUI v0.49.0 for a TrueNAS SCALE 25.10 host with an RTX 2080 Ti.
The image uses PyTorch 2.11.0 with CUDA 12.8. It includes the UI and runtime.
Models, credentials and generated files stay outside the image.

## Test a GitHub Actions image

Use the full commit SHA of a successful main build. From the repository
root on a Docker host, run:

```bash
image=ghcr.io/b11015006/truenas-comfyui:${COMMIT:?Set COMMIT to the build SHA}
docker pull "$image"
bash tests/smoke.sh "$image"
# Optional, requires the NVIDIA Container Toolkit
bash tests/smoke.sh "$image" --gpu
```

The smoke test starts an isolated container with a temporary read-only model tree.
It checks the frontend, workflow node definitions, model listings, and writable paths.
CPU mode submits a small job and verifies the saved PNG. GPU mode tests CUDA
math on a compatible device. This PyTorch build includes the NAS RTX 2080 Ti
(`sm_75`). On the WSL host with a TITAN Xp (`sm_61`), use CPU mode.
Use the real weights on the NAS for an inference test.

## Publish a release

The [image workflow](.github/workflows/image.yml) builds and tests on pull requests,
main pushes with non-Markdown changes, and manual runs. Tested main builds publish a full SHA tag for NAS
validation. Pushing a `vX.Y.Z` tag also publishes the tested
image to `ghcr.io/b11015006/truenas-comfyui` under that tag, the full Git SHA
and `latest`. Compose deploys `latest`.
The workflow uses GitHub's built-in token with package write access. No NAS
or Hugging Face credentials are needed in GitHub.

## Deploy on TrueNAS

Compose uses `JUPITER` with a default of `/mnt/pool1/Jupiter`. Render the
host paths before pasting into TrueNAS. For example, from WSL at the
repository root:

```bash
export JUPITER=/mnt/pool1/Jupiter
docker compose config --no-normalize
```

Use the `services` section of the output. After a verified migration, set
`JUPITER=/mnt/pool0/Jupiter`, render again and update the app. Changing a
local environment variable alone has no effect on TrueNAS.

1. Prepare `$JUPITER/apps/comfyui` for UID/GID 568. Stop writes before copying
   the existing input, output and user directories, including the SQLite database.
   Keep `models` here as an empty mount point. The nested mount hides any files
   previously in that directory.
2. Use one dataset at `$JUPITER/huggingface` as `HF_HOME`. Keep its root private
   (root, 0700) and its `token` file root-only (0600). The cache in `hub/` and
   the ComfyUI categories in `models/` are ordinary directories on that dataset.
   Bind only `$JUPITER/huggingface/models` read-only at `/data/models`. Make
   these directories and weights readable by UID 568. The Klein workflow uses:

   - `diffusion_models/flux3-image-klein-int8-convrot.safetensors`
   - `text_encoders/qwen3vl_4b_int8_convrot.safetensors`
   - `vae/flux2-vae.safetensors`

   The [Qwen Edit workflow](workflows/qwen-edit-api.json) uses the following
   files from [the model repository](https://huggingface.co/ChrisColeTech/qwen-image-edit-uncensored-GGUF).
   Put the contents of `split/` directly under `models/`. The GGUF loader
   searches the encoder's directory for its matching vision projector.

   - `diffusion_models/qwen-image-edit-2511-uncensored-Q4_K_M.gguf`
   - `text_encoders/Qwen2.5-VL-7B-Instruct-q4_0.gguf`
   - `text_encoders/Qwen2.5-VL-7B-Instruct-mmproj-f16.gguf`
   - `vae/qwen_image_vae.safetensors`

3. Confirm NVIDIA support is enabled and the 2080 Ti appears under Apps.
   Compose requests one NVIDIA device. Check the host address and port in
   `compose.yaml` before deploying. Both host paths must already exist.
4. In Apps → Discover Apps → Install via YAML, name the app `comfyui` and
   paste the rendered services. Open ComfyUI through the TrueNAS-Portal app at
   `https://192.168.1.64:10000/comfy/` when healthy (its login protects it). The app itself
   listens on port 80 inside the container, published on `127.0.0.1:10003` only.
   The offline flag disables online features but does not restrict incoming traffic.

## Download individual models on demand

Run the HF CLI in a short-lived `uv` container on the NAS, from
System → Shell as `truenas_admin`. The TrueNAS host has no `uv`, and the
ComfyUI image can't run `hf`: its `click==8.3.1` pin, required by the base
image's `spin`, breaks the CLI in `huggingface_hub` 1.16.1.

The container runs as root without capabilities, which is enough to write the
root-owned dataset and read the root-only token. It mounts `$JUPITER/huggingface`
as `HF_HOME`, so `hf` uses the token there. ComfyUI never sees it, since it
mounts only `models/`. With `--local-dir`, files keep their repository paths,
so a repository using ComfyUI category folders lands in the right place:

```bash
JUPITER=/mnt/pool1/Jupiter
sudo docker run \
  --rm \
  --user 0:0 \
  --cap-drop ALL \
  --security-opt no-new-privileges \
  -e HF_HOME=/hf \
  -e HOME=/tmp \
  -e UV_CACHE_DIR=/tmp/uv \
  -v "$JUPITER/huggingface:/hf" \
  ghcr.io/astral-sh/uv:0.9.30-python3.12-bookworm-slim \
  uvx hf download <owner>/<repo> loras/<file>.safetensors --local-dir /hf/models
```

For a repository with another layout, set `--local-dir` to the category, e.g.
`/hf/models/loras`. Repository subfolders are kept below it. New files are
mode 0644, so UID 568 can read them. `hf` also writes a `.cache/huggingface`
folder next to them, which ComfyUI ignores. Refresh the model lists in ComfyUI
afterwards.

The Klein weights are already in place as hard links into `hub/`. Don't
download them again: that replaces each link with a second copy.

## Check real inference

For an isolated NAS run from the repository root on a Docker host with
the model library mounted, set `COMMIT` as above and run either command:

```bash
bash tests/run-gpu.sh --workflow workflows/klein-api.json
bash tests/run-gpu.sh --workflow workflows/qwen-edit-api.json --input /tmp/circle.png
```

The wrapper uses `MODELS` (default `/mnt/pool1/Jupiter/huggingface/models`),
creates a synthetic input in the container, saves results under `output/gpu.*`
and removes the temporary container. No host ports are exposed.

Run [the inference client](tests/inference.py) with Python 3, requests
and Pillow in the same container as the test server for local GPU and
cgroup measurements. From the repository root, the following examples
also work with a reachable ComfyUI URL supplied via `--server`. In that
case the memory measurements describe the client machine. The default
server is `http://127.0.0.1:80`. Keep the service behind the portal.

```bash
python tests/test_inference.py
python tests/inference.py --workflow workflows/klein-api.json
python tests/fixtures/circle.py create output/circle.png
python tests/inference.py --workflow workflows/qwen-edit-api.json --input output/circle.png
# Use the path printed by the client
python tests/fixtures/circle.py check "$RESULT"
```

The client takes ComfyUI API JSON. Use `--prompt` to replace a prompt,
with `--prompt-node 4` for Klein because it also has a negative prompt.
Use `--input-node` to choose between multiple LoadImage nodes. The client
checks node availability and model choices before queueing. It saves
images under `output/` and reports elapsed time, sampled GPU memory and
local cgroup counters when available. The server keeps its own outputs.
A timeout stops polling and leaves the job running.

The circle check measures blue spans along both center lines and checks
the background corners. Keep model-specific settings such as the reference
method, sampling shift and output size in the workflow JSON.

## NAS validation, 2026-12-25

The [shared image build](https://github.com/b11015006/TrueNAS-ComfyUI/actions/runs/51739376264)
at `31f874b70de213319b1dbf8009155dab72335c50` ran both workflows on the
11 GiB RTX 2080 Ti in isolated containers. Its GHCR manifest digest was
`sha256:3635cd2d913c3bcc205fcda6e2c5d2b865e143c54d9c7d70cf3c1fc5c2e22a37`.
The [expanded CI checks](https://github.com/b11015006/TrueNAS-ComfyUI/actions/runs/51740490708)
passed with the same Dockerfile. Each time below covers one job from
submission through detection of the saved output, including model loading.
GPU figures are sampled across the entire card and can miss brief peaks.

| Workflow | Change from image defaults | Seconds | Peak GPU MiB |
| --- | --- | ---: | ---: |
| Klein, 768 × 768, 32 steps | None | 47.1 | 7,239 |
| Qwen Edit, 1024 × 1024, 4 steps | None | 154.0 | 9,481 |
| Qwen Edit | Remove `--disable-smart-memory` only | 152.2 | 9,481 |
| Qwen Edit | Remove `--disable-dynamic-vram` only | 152.3 | 9,481 |

Klein produced the expected fox in snow. All Qwen runs changed red to blue
and preserved the circle's relative diameter (512 of 1024 pixels on each
center line). The default output matched the prior trial's pixels with
the upstream GGUF loader. Qwen reached the 20 GiB cgroup limit including
file cache. Klein peaked at 12.8 GiB. No run recorded an OOM event.

The single-run differences were under two seconds, so both flags remain
in place. Automatic layer offload works without forcing `--lowvram`.
In an earlier comparison using the original 512 × 512 graph, forcing that
option moved the encoder to CPU and took 306 seconds versus 142 seconds.
That graph failed the edit in both cases. The current workflow uses Plus
conditioning and matches the VAE reference resolution. These timings
do not predict memory use for larger batches or multiple references.

## Compatibility and updates

- comfy-kitchen's PyPI wheels are built with CUDA 13 and need driver 580+.
  TrueNAS 25.10 ships driver 570.172.08 (CUDA 12.8), where those kernels fail to
  launch. The image is built on the PyTorch `-devel` image, where pip compiles
  comfy-kitchen with CUDA 12.8 for `sm_75` only (`COMFY_CUDA_ARCHS=75-real`).
  The image therefore keeps nvcc and git, and is about 41 GB.
- The image uses two forks on their `dev` branches:
  - [b11015006/ComfyUI](https://github.com/b11015006/ComfyUI): upstream v0.49.0,
    plus keeping comfy-kitchen's CUDA backend on when PyTorch is older than
    CUDA 13, and requiring comfy-kitchen from the fork by commit. The Dockerfile
    pins it by commit in its `ADD` line.
  - [b11015006/comfy-kitchen](https://github.com/b11015006/comfy-kitchen):
    upstream v0.2.44, plus letting the cuBLASLt loader find PyTorch's cuBLASLt 12.
    The ComfyUI fork's `requirements.txt` pins it.

  To upgrade, rebase both forks onto the new upstream releases, point the
  ComfyUI fork's `requirements.txt` at the new comfy-kitchen commit, then
  update the commit in the Dockerfile's `ADD` line. Any new ComfyUI commit recompiles comfy-kitchen.
- The entrypoint creates the data directories and runs `python main.py` with PyTorch attention and
  FP32 VAE decoding. Docker arguments like `--cpu` append to these defaults.
  Recheck these settings when changing ComfyUI, the base image or the driver.
- The NAS has 32 GB of system RAM. Compose caps container RAM at 20 GiB, with
  no additional swap. Check host headroom before increasing resolution or batch size.
- Only the pinned [ComfyUI-GGUF](https://github.com/city96/ComfyUI-GGUF)
  folder is allowlisted. The image owns the custom node directory.
  Persistent inputs, outputs, models and user data use explicit paths, so
  adding a folder under `/data/custom_nodes` cannot replace a trusted node.
  Review and pin new dependencies in the Dockerfile before allowlisting them.
- To update, push a new version tag. TrueNAS then marks the app as having an
  image update. Apply it from the Apps page, which pulls `latest` and
  redeploys. A Git push never directly changes the running NAS app.
- `latest` moves on every tagged release, including a re-run of an old tag's
  workflow. Re-run the newest tag's workflow to move it forward again. To roll
  back, set the image to a previous version tag and keep a data backup.
