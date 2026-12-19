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
python3 tests/test_hf_model.py -v
# Optional, requires the NVIDIA Container Toolkit
bash tests/smoke.sh truenas-comfyui:local --gpu
```

The smoke test starts an isolated container with a temporary read-only model tree.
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

The deployment currently references v0.1.0. It already supports the standard
`/data/models` tree. Its old extra search path for `/klein` is unused after
cutover. Publish a new version to deploy the direct Python entrypoint.

For private packages,
sign in to `ghcr.io` in TrueNAS Apps → Configuration using a GitHub username
and a classic PAT with `read:packages` and access to the package.

## Deploy on TrueNAS

Compose uses `JUPITER` with a default of `/mnt/pool1/Jupiter`. Both apps can
share one environment file. Render the host paths before pasting into TrueNAS.
For example, from WSL at the repository root:

```bash
export JUPITER=/mnt/pool1/Jupiter
docker compose config --no-normalize
docker compose -f ../line-viewer/web/deploy/compose.yaml config --no-normalize
```

Use the `services` section of the relevant output. After a verified migration,
set `JUPITER=/mnt/pool0/Jupiter`, render both definitions again and update
the apps. Changing a local environment variable alone has no effect on TrueNAS.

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

3. Confirm NVIDIA support is enabled and the 2080 Ti appears under Apps.
   Compose requests one NVIDIA device. Check the host address and port in
   `compose.yaml` before deploying. Both host paths must already exist.
4. In Apps → Discover Apps → Install via YAML, name the app `comfyui` and
   paste the rendered services. Open [ComfyUI](http://192.168.1.64:8188) when healthy.
   This endpoint has no authentication. Limit access to trusted LAN clients.
   The offline flag disables online features but does not restrict incoming traffic.

## Download individual models on demand

For a repository using ComfyUI category folders, run the HF CLI from a trusted
environment with write access to the model dataset. Download only the desired
files. This preserves the repository layout. Keep credentials outside the mount.
Use the cache option below for weights already linked to avoid overwriting a
shared blob. The CLI reads the token from `$HF_HOME/token` by default.

```bash
export JUPITER=/mnt/pool1/Jupiter
export HF_HOME="$JUPITER/huggingface"
uvx hf download black-forest-labs/flux-3-image-klein-comfy \
  diffusion_models/flux3-image-klein-int8-convrot.safetensors \
  text_encoders/qwen3vl_4b_int8_convrot.safetensors vae/flux2-vae.safetensors \
  --revision 09192d1abae1e57e1a2fcbc5b701cd1d9e2abd51 --local-dir "$HF_HOME/models"
```

### Reuse an existing cache instead

If the weights already exist, preserve the HF cache structure under
`$JUPITER/huggingface/hub`. The optional [helper](scripts/hf_model.py)
uses a short-lived container with the locally cached v0.1.0 image.
Keep the script in a root-controlled location. For each of the three files,
create a hard link from the cached blob into the category directory:

```bash
for file in diffusion_models/flux3-image-klein-int8-convrot.safetensors \
            text_encoders/qwen3vl_4b_int8_convrot.safetensors vae/flux2-vae.safetensors
do
  sudo JUPITER="$JUPITER" python3 scripts/hf_model.py \
    black-forest-labs/flux-3-image-klein-comfy "$file" \
    --revision 09192d1abae1e57e1a2fcbc5b701cd1d9e2abd51 --offline
done
```

The cache and categories must be folders within the **same huggingface dataset**.
Hard links share file contents and permissions. Avoid recursive ownership
changes. Offline mode omits the token and disables networking. Online mode
mounts `$JUPITER/huggingface/token` read-only if present. Use
`--category` for files outside standard category folders and `--name` for
collisions. Refresh the model lists after adding files.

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

Look for a successful result and a PNG in `$JUPITER/apps/comfyui/output`.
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
