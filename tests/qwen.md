# Qwen Image Edit 2511 on the RTX 2080 Ti

The [trial workflow](../.github/workflows/qwen.yml) builds a separate image
on GitHub Actions from a pinned GHCR base and a pinned [loader](https://github.com/ChrisColeTech/ComfyUI-GGUF-Loader).
It checks node registration on CPU, then publishes only `qwen-<commit>`.
Production Compose and the `latest` tag are independent of this test.

The [model card](https://huggingface.co/ChrisColeTech/qwen-image-edit-uncensored-GGUF?not-for-all-audiences=true)
lists the four split files. The [API workflow](../workflows/qwen-edit-api.json)
uses the Q4_K_M file, one 512 × 512 image, four Euler steps and CFG 1.
The vision projector belongs beside the encoder for automatic discovery.
Check the server log for projector loading if the edit ignores its input.

## Offline client test

Run `python tests/test_qwen.py` with Pillow installed. The tests simulate
ComfyUI responses and use synthetic images. They do not load any weights.

## GPU test

Use Bash from the repository root on a Docker host with NVIDIA support.
Check free disk space for about 18 GB of weights plus the image layers.
Unload models in both existing GPU apps and check available RAM and VRAM
before running. CPU offload still counts toward the 20 GiB container limit.

1. Export `QWEN_COMMIT` as the full SHA of a successful trial build.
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
circle on white. A nonblank PNG proves inference completed, while the center
color check alone cannot establish that the shape and background were preserved.
If the process dies, inspect the state and server log for container OOM or
CUDA errors and check the NAS kernel log for a host OOM.
