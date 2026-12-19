#!/usr/bin/env python3
"""Download a Hugging Face safetensors file on the Docker host and link it into ComfyUI."""

import argparse
import os
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys
from urllib.parse import unquote, urlsplit

IMAGE = "ghcr.io/b11015006/truenas-comfyui@sha256:b204ec7b58b0dd6c1396aca11212be7b6aad76c7361f3939f84771c398eb4821"
JUPITER = Path(os.environ.get("JUPITER") or "/mnt/pool1/Jupiter")
HF_HOME = JUPITER / "huggingface"
MODELS = HF_HOME / "models"
HUB = HF_HOME / "hub"
TOKEN = HF_HOME / "token"
CATEGORIES = ("checkpoints", "diffusion_models", "text_encoders", "vae", "loras",
              "controlnet", "clip_vision", "embeddings", "upscale_models")
# Only this short-lived process can read the token. Never run model repository code.
WORKER = """
import os, sys
from pathlib import Path
from huggingface_hub import hf_hub_download
from safetensors import safe_open

repo, filename, revision, offline = sys.argv[1:]
try:
    snapshot = hf_hub_download(repo_id=repo, filename=filename, revision=revision,
        cache_dir="/hub", local_files_only=offline=="1",
        token=True if os.path.isfile("/run/hf-token") else False)
    blob = Path(snapshot).resolve(strict=True)
    with safe_open(blob, framework="np") as weights:
        if not weights.keys():
            raise ValueError("empty weights")
    print(blob.relative_to("/hub"))
except Exception as exc:
    status = getattr(getattr(exc, "response", None), "status_code", None)
    print("Download or validation failed:", type(exc).__name__, status or "", file=sys.stderr)
    sys.exit(1)
"""


def parse_args(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", help="owner/repo or a huggingface.co resolve/blob file URL")
    parser.add_argument("file", nargs="?", help="repository-relative .safetensors path")
    parser.add_argument("--revision", help="branch, tag or commit (default main)")
    parser.add_argument("--category", choices=CATEGORIES, help="defaults to the file's first directory")
    parser.add_argument("--name", help="optional local filename, including .safetensors")
    parser.add_argument("--offline", action="store_true", help="use only a cached file")
    args = parser.parse_args(argv)
    if "://" in args.source:
        url = urlsplit(args.source)
        parts = unquote(url.path).strip("/").split("/", 4)
        if (url.scheme != "https" or url.netloc != "huggingface.co" or len(parts) != 5
                or parts[2] not in ("resolve", "blob") or args.file or args.revision):
            parser.error("use a huggingface.co/owner/repo/resolve/revision/file URL alone")
        args.source, args.revision, args.file = "/".join(parts[:2]), parts[3], parts[4]
    args.revision = args.revision or "main"
    if not re.fullmatch(r"[\w-]+/[\w.-]+", args.source, flags=re.ASCII):
        parser.error("expected owner/repo")
    for value in (args.source, args.file, args.revision):
        if not value or "\\" in value or not value.isprintable() or any(
            part in ("", ".", "..") for part in value.split("/")
        ):
            parser.error("invalid repository, file or revision")
    path = PurePosixPath(args.file)
    args.name = args.name or path.name
    if (path.suffix != ".safetensors" or Path(args.name).name != args.name
            or "\\" in args.name or args.name.startswith(".") or not args.name.isprintable()
            or not args.name.endswith(".safetensors")):
        parser.error("expected a .safetensors file and a plain .safetensors output name")
    args.category = args.category or path.parts[0]
    if args.category not in CATEGORIES:
        parser.error("specify --category for this file")
    return args


def fetch(args):
    hub = HUB
    cmd = ["docker", "run", "--rm", "-i", "--pull=never", "--user", f"{os.geteuid()}:{os.getegid()}",
           "--read-only", "--tmpfs", "/tmp", "--cap-drop", "ALL",
           "--security-opt", "no-new-privileges", "--memory", "2g",
           "--mount", f"type=bind,src={hub},dst=/hub",
           "-e", "HF_HOME=/tmp/hf", "-e", "HF_HUB_DISABLE_XET=1",
           "-e", "HF_HUB_DOWNLOAD_TIMEOUT=300", "-e", "HF_HUB_DISABLE_TELEMETRY=1"]
    token = TOKEN
    if args.offline:
        cmd += ["--network", "none"]
    else:
        cmd += ["-e", "HF_HUB_OFFLINE=0"]
        if token.is_file():
            cmd += ["--mount", f"type=bind,src={token},dst=/run/hf-token,readonly",
                    "-e", "HF_TOKEN_PATH=/run/hf-token"]
    cmd += ["--entrypoint", "python", IMAGE, "-", args.source, args.file,
            args.revision, str(int(args.offline))]
    result = subprocess.run(cmd, input=WORKER, text=True, stdout=subprocess.PIPE, check=True)
    relative = result.stdout.strip()
    expected = "models--" + args.source.replace("/", "--") + "/blobs/"
    if not relative.startswith(expected) or not re.fullmatch("[0-9a-f]{40}|[0-9a-f]{64}", relative[len(expected):]):
        raise ValueError("Unexpected cache location")
    blob = hub / relative
    if (blob.resolve(strict=True) != blob or not blob.is_file()
            or not blob.stat().st_mode & 0o004 or blob.stat().st_mode & 0o022):
        raise ValueError("Expected a readable regular cache blob")
    return blob


def publish(blob, category, name):
    # Refuse symlinks when opening model directories as root.
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    parent = os.open(MODELS, flags)
    try:
        try:
            os.mkdir(category, 0o755, dir_fd=parent)
        except FileExistsError:
            pass
        fd = os.open(category, flags, dir_fd=parent)
    finally:
        os.close(parent)
    try:
        try:
            os.link(blob, name, dst_dir_fd=fd, follow_symlinks=False)
        except FileExistsError:
            if os.path.samestat(blob.stat(), os.stat(name, dir_fd=fd, follow_symlinks=False)):
                return "Already linked"
            raise ValueError("Another file has this name. Choose a different --name.") from None
        return "Linked"
    finally:
        os.close(fd)


if __name__ == "__main__":
    args = parse_args()
    try:
        if os.geteuid() != 0:
            sys.exit("Run with sudo on the NAS to access the private cache.")
        os.umask(0o022)
        if MODELS.stat().st_dev != HUB.stat().st_dev:
            sys.exit("The cache and model directory must share a filesystem for hard links.")
        status = publish(fetch(args), args.category, args.name)
        print(f"{status} {MODELS}/{args.category}/{args.name}. Refresh ComfyUI model lists.")
    except subprocess.CalledProcessError:
        sys.exit("Check the local Docker image, model access and cache.")
    except (OSError, ValueError) as err:
        sys.exit(str(err))
