"""Submit an API workflow to a running ComfyUI instance and collect its images."""
import argparse
import json
import subprocess
import time
from pathlib import Path

import requests


def target(graph, classes, node_id=None):
    ids = [key for key, node in graph.items() if node["class_type"] in classes]
    if node_id is None and len(ids) == 1:
        node_id = ids[0]
    if node_id not in ids:
        raise ValueError(f"Specify a node ID from {ids} for {classes}")
    return graph[node_id]["inputs"]


def validate(graph, nodes):
    errors = []
    for key, node in graph.items():
        name = node["class_type"]
        if name not in nodes:
            errors.append(f"{key}: missing node {name}")
            continue
        inputs = node["inputs"]
        required = nodes[name]["input"]["required"]
        for field, spec in required.items():
            if field not in inputs:
                errors.append(f"{key}: missing {field}")
            elif (field.endswith("_name") or field == "type") and isinstance(inputs[field], str):
                choices = spec[0] if isinstance(spec[0], list) else (
                    spec[1].get("options") if len(spec) > 1 else None)
                if choices is not None and inputs[field] not in choices:
                    errors.append(f"{key}: unavailable {field} {inputs[field]}")
    if errors:
        raise ValueError("\n".join(errors))


def gpu_used():
    try:
        result = subprocess.check_output(
            ["nvidia-smi", "--query-gpu=memory.used", "--format=csv,noheader,nounits"],
            text=True, timeout=3, stderr=subprocess.DEVNULL)
        return [int(value) for value in result.splitlines()]
    except (OSError, ValueError, subprocess.SubprocessError):
        return []


def request(url, **kwargs):
    method = "POST" if "files" in kwargs or "json" in kwargs else "GET"
    response = requests.request(method, url, timeout=60, **kwargs)
    if not response.ok:
        raise RuntimeError(f"HTTP {response.status_code}: {response.text[:1200]}")
    return response


def run(args):
    graph = json.loads(args.workflow.read_text(encoding="utf-8"))
    url = args.server.rstrip("/") + "/"
    validate(graph, request(url + "object_info").json())
    if args.prompt is not None:
        fields = target(graph, {node["class_type"] for node in graph.values()
                               if "prompt" in node["inputs"] or "text" in node["inputs"]},
                        args.prompt_node)
        fields["prompt" if "prompt" in fields else "text"] = args.prompt
    if args.input:
        fields = target(graph, {"LoadImage"}, args.input_node)
        with args.input.open("rb") as file:
            uploaded = request(url + "upload/image", files={"image": (args.input.name, file)}).json()
        fields["image"] = "/".join(filter(None, [uploaded.get("subfolder"), uploaded["name"]]))

    started = time.monotonic()
    job = request(url + "prompt", json={"prompt": graph}).json()["prompt_id"]
    print("Queued", job, flush=True)
    peak = []
    try:
        while time.monotonic() - started < args.timeout:
            for i, used in enumerate(gpu_used()):
                if len(peak) <= i:
                    peak.append(0)
                peak[i] = max(peak[i], used)
            result = request(url + "history/" + job).json().get(job)
            if result:
                break
            time.sleep(2)
        else:
            raise TimeoutError(f"Stopped waiting for {job}. The server may still be processing it.")
        if result["status"]["status_str"] != "success":
            raise RuntimeError(str(result["status"]["messages"])[-2500:])
        print(f"Completed in {time.monotonic() - started:.1f}s")
        images = [img for output in result["outputs"].values()
                  for img in output.get("images", []) if img.get("type") == "output"]
        if not images:
            raise RuntimeError("No saved images in history")
        args.output.mkdir(parents=True, exist_ok=True)
        for index, meta in enumerate(images):
            data = request(url + "view", params=meta).content
            name = Path(meta["filename"]).name
            destination = args.output / f"{job}-{index}-{name}"
            with destination.open("xb") as file:
                file.write(data)
            print("Saved", destination)
    finally:
        print("Sampled local GPU peaks (MiB):", peak)
        for key in ("memory.peak", "memory.events"):
            path = Path("/sys/fs/cgroup") / key
            if path.is_file():
                print("Local cgroup", key, path.read_text().strip())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--workflow", type=Path, required=True)
    parser.add_argument("--server", default="http://127.0.0.1:80")
    parser.add_argument("--input", type=Path)
    parser.add_argument("--input-node")
    parser.add_argument("--prompt")
    parser.add_argument("--prompt-node")
    parser.add_argument("--timeout", type=int, default=1800)
    parser.add_argument("--output", type=Path, default=Path("output"))
    run(parser.parse_args())
