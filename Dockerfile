# syntax=docker/dockerfile:1
# One stage on the PyTorch -devel image: pip builds comfy-kitchen from the Git
# line in the ComfyUI fork's requirements.txt, so the image keeps nvcc and git.
FROM pytorch/pytorch:2.11.0-cuda12.8-cudnn9-devel@sha256:53ab3de62f6101d1e42f9be28623ab7a468a24c070d632f211ed576e30b6abd3

LABEL org.opencontainers.image.source="https://github.com/b11015006/TrueNAS-ComfyUI" \
      org.opencontainers.image.title="TrueNAS ComfyUI" \
      org.opencontainers.image.version="0.49.0"

# pip needs git to clone comfy-kitchen and its submodules.
RUN apt-get update && \
    apt-get install -y --no-install-recommends git && \
    rm -rf /var/lib/apt/lists/*

# b11015006/ComfyUI (dev branch), pinned by commit: upstream v0.49.0, plus
# keeping comfy-kitchen's CUDA backend on with CUDA 12.8, plus requiring
# b11015006/comfy-kitchen by commit (upstream v0.2.44 + cuBLASLt 12 loader fix).
ADD https://github.com/b11015006/ComfyUI.git#7bef79107e811a586f3a30d9a9c6153415d30d1b /opt/ComfyUI

# comfy-kitchen's PyPI wheels are built with CUDA 13 and need driver 580+.
# TrueNAS 25.10 ships driver 570 (CUDA 12.8), so pip compiles it here with
# CUDA 12.8, for the RTX 2080 Ti (sm_75) only.
ENV COMFY_CUDA_ARCHS=75-real

WORKDIR /opt/ComfyUI
RUN python -m pip install --no-cache-dir --break-system-packages \
      -r requirements.txt \
      'torch==2.11.0+cu128' \
      'click==8.3.1'

# Keep executable nodes in the read-only image tree, outside writable /data.
ADD https://github.com/city96/ComfyUI-GGUF.git#6ea2651e7df66d7585f6ffee804b20e92fb38b8a /opt/ComfyUI/custom_nodes/ComfyUI-GGUF
RUN python -m pip install --no-cache-dir --break-system-packages \
      'gguf==0.19.0' sentencepiece protobuf

RUN groupadd --gid 568 comfy && \
    useradd \
      --system \
      --uid 568 \
      --gid 568 \
      --home-dir /home/comfy \
      --shell /usr/sbin/nologin \
      comfy && \
    install -d -o 568 -g 568 /data /home/comfy

ENV HOME=/home/comfy
ENV HF_HUB_OFFLINE=1
ENV OMP_NUM_THREADS=2
ENV PYTHONUNBUFFERED=1
ENV PYTHONDONTWRITEBYTECODE=1

USER 568:568
EXPOSE 80

HEALTHCHECK --interval=20s --timeout=5s --start-period=120s --retries=3 \
    CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:80/system_stats', timeout=3).close()"

# ComfyUI validates the user directory before it initializes the database.
ENTRYPOINT ["sh", "-ec", "mkdir -p /data/user /data/input /data/output && exec python main.py \"$@\"", "comfyui", \
    "--listen", "0.0.0.0", \
    "--port", "80", \
    "--models-directory", "/data/models", \
    "--user-directory", "/data/user", \
    "--input-directory", "/data/input", \
    "--output-directory", "/data/output", \
    "--temp-directory", "/tmp/comfy", \
    "--offline", \
    "--disable-all-custom-nodes", \
    "--whitelist-custom-nodes", "ComfyUI-GGUF", \
    "--use-pytorch-cross-attention", \
    "--disable-dynamic-vram", \
    "--disable-smart-memory", \
    "--fp32-vae", \
    "--preview-method", "none"]
