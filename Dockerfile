# syntax=docker/dockerfile:1
ARG BASE=pytorch/pytorch:2.11.0-cuda12.8-cudnn9-runtime@sha256:eee11b3b3872a8c838e35ef48f08b2d5def2080902c7f666831310ca1a0ef2be


# ---------------------------------------------------------------------------
# Stage 1: build comfy-kitchen
#
# comfy-kitchen's PyPI wheels are built with CUDA 13 and need driver 580+.
# TrueNAS 25.10 ships driver 570 (CUDA 12.8), so build it from source with
# CUDA 12.8, for the RTX 2080 Ti (sm_75) only.
# ---------------------------------------------------------------------------
FROM ${BASE} AS comfy-kitchen

# CUDA 12.8 compiler and headers from NVIDIA's apt repository.
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
      wget \
      ca-certificates \
      python3-dev && \
    wget -q https://developer.download.nvidia.com/compute/cuda/repos/ubuntu2404/x86_64/cuda-keyring_1.1-1_all.deb && \
    dpkg -i cuda-keyring_1.1-1_all.deb && \
    rm cuda-keyring_1.1-1_all.deb && \
    apt-get update && \
    apt-get install -y --no-install-recommends \
      cuda-nvcc-12-8 \
      cuda-cudart-dev-12-8 \
      libcublas-dev-12-8 \
      libnvjitlink-dev-12-8 && \
    rm -rf /var/lib/apt/lists/*

# v0.2.44, pinned by commit (with its submodules).
ADD https://github.com/Comfy-Org/comfy-kitchen.git#ab8e3cb3656344814806ef58622389ffbe0dbedf /src
WORKDIR /src

# The cuBLASLt loader only looks for version 13. Let it find PyTorch's
# cuBLASLt 12, which matches the CUDA 12.8 headers used here.
RUN grep -Fq '"libcublasLt.so.13",' comfy_kitchen/backends/cuda/cublaslt_runtime.h && \
    sed -i 's|^\( *\)"libcublasLt.so.13",|&\n\1"libcublasLt.so.12",|' \
      comfy_kitchen/backends/cuda/cublaslt_runtime.h && \
    grep -Fq '"libcublasLt.so.12",' comfy_kitchen/backends/cuda/cublaslt_runtime.h

ENV CUDA_HOME=/usr/local/cuda-12.8
ENV PATH=/usr/local/cuda-12.8/bin:$PATH
ENV COMFY_CUDA_ARCHS=75-real

RUN python -m pip install --no-cache-dir --break-system-packages \
      'nanobind>=2.0.0' \
      'cmake>=3.26' \
      ninja \
      'setuptools>=61' \
      wheel && \
    python -m pip wheel --no-deps --no-build-isolation -w /wheels .


# ---------------------------------------------------------------------------
# Stage 2: ComfyUI runtime image
# ---------------------------------------------------------------------------
FROM ${BASE}

LABEL org.opencontainers.image.source="https://github.com/b11015006/TrueNAS-ComfyUI" \
      org.opencontainers.image.title="TrueNAS ComfyUI" \
      org.opencontainers.image.version="0.49.0"

WORKDIR /opt/ComfyUI

# v0.49.0, pinned by commit.
ADD https://github.com/Comfy-Org/ComfyUI.git#81ede5430d11d1b4020e8bf0d84fbf990896696e .

# Install ComfyUI's requirements, then replace the PyPI comfy-kitchen with the
# CUDA 12.8 build. Fail if ComfyUI starts requiring a different version than
# the one built above.
RUN --mount=type=bind,from=comfy-kitchen,source=/wheels,target=/wheels \
    grep -Fxq 'comfy-kitchen==0.2.44' requirements.txt && \
    python -m pip install --no-cache-dir --break-system-packages \
      -r requirements.txt \
      'torch==2.11.0+cu128' \
      'click==8.3.1' && \
    python -m pip install --no-cache-dir --break-system-packages --no-deps --force-reinstall \
      /wheels/comfy_kitchen-0.2.44-*.whl

# ComfyUI disables comfy-kitchen's CUDA backend when PyTorch is older than
# CUDA 13, because the PyPI wheel needs it. The build above runs on CUDA 12.8.
RUN grep -Fxq '        if cuda_version < (13,):' comfy/quant_ops.py && \
    sed -i 's/^        if cuda_version < (13,):$/        if cuda_version < (12, 8):/' \
      comfy/quant_ops.py && \
    grep -Fxq '        if cuda_version < (12, 8):' comfy/quant_ops.py

RUN groupadd --gid 568 comfy && \
    useradd --system --uid 568 --gid 568 \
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
EXPOSE 8188

HEALTHCHECK --interval=20s --timeout=5s --start-period=120s --retries=3 \
    CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8188/system_stats', timeout=3).close()"

ENTRYPOINT ["python", "main.py", \
    "--listen", "0.0.0.0", \
    "--port", "8188", \
    "--base-directory", "/data", \
    "--temp-directory", "/tmp/comfy", \
    "--offline", \
    "--disable-all-custom-nodes", \
    "--use-pytorch-cross-attention", \
    "--disable-dynamic-vram", \
    "--disable-smart-memory", \
    "--fp32-vae", \
    "--preview-method", "none"]
