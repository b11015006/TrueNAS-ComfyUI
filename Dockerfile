FROM pytorch/pytorch:2.11.0-cuda12.8-cudnn9-runtime@sha256:eee11b3b3872a8c838e35ef48f08b2d5def2080902c7f666831310ca1a0ef2be

LABEL org.opencontainers.image.source="https://github.com/b11015006/TrueNAS-ComfyUI" \
      org.opencontainers.image.title="TrueNAS ComfyUI" \
      org.opencontainers.image.version="0.49.0"

WORKDIR /opt/ComfyUI
ADD --checksum=sha256:3829385cb48a0b4c297dbdc2e0421bd62372631a1912521eb08e111e4f58ccad https://codeload.github.com/Comfy-Org/ComfyUI/zip/refs/tags/v0.49.0 /tmp/comfy.zip
RUN python -m zipfile -e /tmp/comfy.zip /tmp && \
    cp -a /tmp/ComfyUI-0.49.0/. . && rm -rf /tmp/ComfyUI-0.49.0 /tmp/comfy.zip && \
    python -m pip install --no-cache-dir --break-system-packages \
      -r requirements.txt 'torch==2.11.0+cu128' 'click==8.3.1'

# Driver 570.172.08 cannot launch the bundled Sage INT8 attention kernel.
# Fail the build if upstream changes the detection code.
RUN grep -Fxq 'COMFY_KITCHEN_INT8_ATTENTION_IS_AVAILABLE = comfy_kitchen.int8_attention_is_available()' comfy/ldm/modules/attention.py && \
    sed -i 's/^COMFY_KITCHEN_INT8_ATTENTION_IS_AVAILABLE = .*/COMFY_KITCHEN_INT8_ATTENTION_IS_AVAILABLE = False/' comfy/ldm/modules/attention.py && \
    groupadd --gid 568 comfy && \
    useradd --system --uid 568 --gid 568 --home-dir /home/comfy --shell /usr/sbin/nologin comfy && \
    install -d -o 568 -g 568 /data /home/comfy

COPY extra_model_paths.yaml ./
ENV HOME=/home/comfy HF_HUB_OFFLINE=1 OMP_NUM_THREADS=2 PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
USER 568:568
EXPOSE 8188
HEALTHCHECK --interval=20s --timeout=5s --start-period=120s --retries=3 \
    CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8188/system_stats', timeout=3).close()"
ENTRYPOINT ["python", "main.py", \
    "--listen", "0.0.0.0", "--port", "8188", \
    "--base-directory", "/data", "--temp-directory", "/tmp/comfy", \
    "--offline", "--disable-all-custom-nodes", \
    "--use-pytorch-cross-attention", "--disable-dynamic-vram", "--disable-smart-memory", \
    "--fp32-vae", "--preview-method", "none"]
