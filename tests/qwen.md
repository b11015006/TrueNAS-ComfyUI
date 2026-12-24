# Qwen Image Edit 2511 on the RTX 2080 Ti

The [trial workflow](../.github/workflows/qwen.yml) builds a separate image
on GitHub Actions from a pinned GHCR base and a pinned [loader](https://github.com/ChrisColeTech/ComfyUI-GGUF-Loader).
It checks node registration on CPU, then publishes only `qwen-<commit>`.
Production Compose and the `latest` tag are independent of this test.

The [model card](https://huggingface.co/ChrisColeTech/qwen-image-edit-uncensored-GGUF?not-for-all-audiences=true)
lists the four split files. The [API workflow](../workflows/qwen-edit-api.json)
uses the Q4_K_M file, one 1024 × 1024 output, four Euler steps and CFG 1.
The vision projector belongs beside the encoder for automatic discovery.
Check the server log for projector loading if the edit ignores its input.

## TrueNAS results, 2026-12-25

[GitHub Actions run 51630854780](https://github.com/b11015006/TrueNAS-ComfyUI/actions/runs/51630854780)
published the tested image. Its SHA-256 digest was
`f8320db919b011d7ce9c5f80e0011eec8090ed07a6aebdd4a5c924454da8e87d`.
A disposable TrueNAS app ran the image offline on the RTX 2080 Ti with
the four SHA-256-verified weights mounted read-only. The input was a
512 × 512 white square with a centered red circle half the frame width.

| Output | Encoder and memory policy | Seconds | Observed edit |
| --- | --- | ---: | --- |
| 512 × 512 | Edit, low VRAM | 306.2 | Unrelated scene |
| 512 × 512 | Edit, automatic | 142.4 | Center stayed red |
| 512 × 512 | Edit Plus, automatic | 130.2 | Blue circle filled the frame |
| 1024 × 1024 | Edit Plus, automatic | 164.3 | Centered blue circle, white background, correct scale |

Times run from API submission through saved PNG detection, including model
loading. Each row is a single trial. A repeat of the second graph after a
failed override is excluded. The first three rows used the earlier CI image
at `523361e` with runtime overrides for the automatic and Plus trials.
The last row ran the final image directly.

The [ComfyUI 2511 template](https://github.com/Comfy-Org/workflow_templates/blob/main/templates/image_qwen_image_edit_2511.json)
informed the Plus encoder, `index_timestep_zero` and sampling shift 3.1.
Matching the 1024 × 1024 VAE reference preserved the circle's relative size.
The final PNG's blue pixels spanned 256 through 767 along both center lines
(blue above red by 50 and green by 30). The workflow in the PNG matched
the repo apart from ComfyUI's runtime input hash.

Four sampling steps took 78.2 seconds. The highest GPU usage sampled every
three seconds was 9,545 MiB across the card. The transformer loaded 7,390 MiB
on GPU and offloaded 3,835 MiB. Cgroup memory reached 20 GiB including file
cache, with zero OOM events. Keep other large GPU workloads idle. This
single simple edit does not establish quality or memory headroom for photos,
multiple references or larger batches.

## Offline client test

Run `python tests/test_qwen.py` with Pillow installed. The tests simulate
ComfyUI responses and use synthetic images. They do not load any weights.

## GPU test

Use Bash from the repository root on a Docker host with NVIDIA support.
Check free disk space for about 18 GB of weights plus the image layers.
Unload models in both existing GPU apps and check available RAM and VRAM
before running. CPU offload still counts toward the 20 GiB container limit.

1. Run `export QWEN_COMMIT=869a7d4ae11d8f3985d724db24064969c8838bcb`.
   The four verified weights are already under the runner's default
   `/mnt/pool1/Jupiter/apps/qwen-2511-test` on this NAS. Skip step 2 there.
2. Stage only the four public weights. The example uses an installed HF CLI
   on a machine with write access to Jupiter. Keep the resulting tree readable
   by UID 568. The pinned revision is the source of the author's example.

   ```bash
   export QWEN_MODELS=/mnt/pool1/Jupiter/apps/qwen-2511-test
   mkdir -p "$QWEN_MODELS"
   hf download ChrisColeTech/qwen-image-edit-uncensored-GGUF \
     --revision e457782c5687631f44e457134d7bbbb7daf6f072 \
     --local-dir "$QWEN_MODELS/source" \
     split/diffusion_models/qwen-image-edit-2511-uncensored-Q4_K_M.gguf \
     split/text_encoders/Qwen2.5-VL-7B-Instruct-q4_0.gguf \
     split/text_encoders/Qwen2.5-VL-7B-Instruct-mmproj-f16.gguf \
     split/vae/qwen_image_vae.safetensors
   export QWEN_MODELS="$QWEN_MODELS/source/split"
   ```

3. Run `bash tests/qwen-nas.sh`. The script pulls the CI image and runs
   it offline with a read-only model mount, temporary data, no published ports and no access to the production app's database.

The runner removes the container on exit. It retains the test image, weights
and a private `output-qwen.*` folder with logs, container state, available
cgroup peak memory in bytes (including file cache), and any output PNG.
The client waits up to 30 minutes for completion. Check the image for a blue
circle on white. The client checks the center and corners. Inspect the circle's
size separately since an oversized blue circle can still pass these checks.
If the process dies, inspect the state and server log for container OOM or
CUDA errors and check the NAS kernel log for a host OOM.
