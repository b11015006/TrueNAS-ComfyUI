# TrueNAS ComfyUI

Build ComfyUI v0.49.0 for a TrueNAS SCALE 25.10 host with an RTX 2080 Ti.
The image uses PyTorch 2.11.0 with CUDA 12.8. It includes the UI and runtime.
Models, credentials and generated files stay outside the image.

## Test locally in Ubuntu on WSL

Use Docker Engine in the Ubuntu distro. Run from the repository root.

```bash
docker compose config -q
docker build -t truenas-comfyui:local .
bash tests/smoke.sh
# Optional, requires the NVIDIA Container Toolkit
bash tests/smoke.sh truenas-comfyui:local --gpu
```

The smoke test starts an isolated container with a temporary mock Hugging Face cache.
It checks the frontend, workflow node definitions, model listings, and writable paths.
CPU mode submits a small job and verifies the saved PNG. GPU mode tests CUDA
math on a compatible device. This PyTorch build includes the NAS RTX 2080 Ti
(`sm_75`). On the WSL host with a TITAN Xp (`sm_61`), use CPU mode.
Use the real weights on the NAS for an inference test.

## Publish a release

The [image workflow](.github/workflows/image.yml) builds and tests on pull requests,
main pushes, and manual runs. Pushing a tag like `v0.1.0` also publishes the tested
image to `ghcr.io/b11015006/truenas-comfyui` under that tag and the full Git SHA.
The workflow uses GitHub's built-in token with package write access. No NAS
or Hugging Face credentials are needed in GitHub.

For the first release, after committing and pushing the repository, run
`git tag v0.1.0` and `git push origin v0.1.0`. Confirm the package is available
before installing the matching [compose.yaml](compose.yaml). For private packages,
sign in to `ghcr.io` in TrueNAS Apps → Configuration using a GitHub username
and a classic PAT with `read:packages` and access to the package.

## Deploy on TrueNAS

1. Prepare a dedicated `/mnt/pool1/comfyui` directory or dataset. Grant the
   container user (UID/GID 568) write access, including to any existing subdirectories.
   ComfyUI creates `input` and `user` (workflows, settings and database) on startup
   and `output` on the first save. Create `models` if adding local weights.
   Back these up before upgrading or retiring pool1.
2. Keep the entire existing Klein repository directory mounted at `/klein`
   read-only. Its snapshot symlinks resolve into the sibling `blobs` directory.
   [extra_model_paths.yaml](extra_model_paths.yaml) selects the cached revision.
   The required files are `flux3-image-klein-int8-convrot.safetensors`,
   `qwen3vl_4b_int8_convrot.safetensors` and `flux2-vae.safetensors`.
   The parent HF home contains a private token and must stay outside this mount.
3. Confirm NVIDIA support is enabled and the 2080 Ti appears under Apps.
   Compose requests one NVIDIA device. Check the host address and port in
   `compose.yaml` before deploying. Both host paths must already exist.
4. In Apps → Discover Apps → Install via YAML, name the app `comfyui` and
   paste the Compose file. Open [ComfyUI](http://192.168.1.64:8188) when healthy.
   This endpoint has no authentication. Limit access to trusted LAN clients.
   The offline flag disables online features but does not restrict incoming traffic.

## Check real inference

The included [Klein workflow](workflows/klein-api.json) uses ComfyUI API format.
From PowerShell in this repository, queue one 768×768, 32-step generation.

```powershell
$server = 'http://192.168.1.64:8188'
$flow = Get-Content -Raw workflows/klein-api.json | ConvertFrom-Json
$body = @{ prompt = $flow } | ConvertTo-Json -Depth 20
$job = Invoke-RestMethod -Method Post -Uri "$server/prompt" -ContentType 'application/json' -Body $body
$job.prompt_id
# After completion
Invoke-RestMethod -Uri "$server/history/$($job.prompt_id)"
```

Look for a successful result and a PNG in `/mnt/pool1/comfyui/output`.
Change the seed at node 8 for a new render.

## Compatibility and updates

- The tested 570.172.08 driver failed to launch Comfy Kitchen INT8 attention.
  The Dockerfile disables that kernel and checks the upstream line before editing.
  The Dockerfile starts `python main.py` directly with PyTorch attention and
  FP32 VAE decoding. Docker arguments like `--cpu` append to these defaults. Recheck this
  workaround when changing ComfyUI, the base image or the driver.
- The NAS has 32 GB of system RAM. Compose caps container RAM at 20 GiB, with
  no additional swap. Check host headroom before increasing resolution or batch size.
- Custom nodes are disabled. Add reviewed dependencies at build time if needed.
- To update, publish a new version and change the image tag in TrueNAS.
  Keep the previous tag and data backup for rollback. A Git push never directly
  changes the running NAS app.
