"""Run inside the disposable ComfyUI container with the model tree mounted."""
import json
import time
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from PIL import Image, ImageDraw, ImageStat


def api(route, payload=None):
    body = json.dumps(payload).encode() if payload is not None else None
    req = Request("http://127.0.0.1:80/" + route, data=body,
                  headers={"Content-Type": "application/json"})
    try:
        with urlopen(req, timeout=60) as response:
            return json.load(response)
    except HTTPError as error:
        raise RuntimeError(error.read().decode(errors="replace")) from error


def fixture(path):
    image = Image.new("RGB", (512, 512), "white")
    ImageDraw.Draw(image).ellipse((128, 128, 383, 383), fill="red")
    image.save(path)


def check_output(path):
    with Image.open(path) as result:
        if result.format != "PNG" or result.size != (512, 512):
            raise ValueError("Expected one 512 x 512 PNG")
        rgb = result.convert("RGB")
        if max(ImageStat.Stat(rgb).stddev) < 1:
            raise ValueError("Output is blank")
        r, g, b = ImageStat.Stat(rgb.crop((192, 192, 320, 320))).mean
        print("Center RGB:", round(r), round(g), round(b))
        if b <= max(r, g):
            print("Warning: inference completed but the center is not predominantly blue")


def run(graph, data):
    fixture(data / "input/qwen-circle.png")
    missing = {n["class_type"] for n in graph.values()} - api("object_info").keys()
    if missing:
        raise RuntimeError(f"Missing nodes: {sorted(missing)}")
    print("Device:", api("system_stats")["devices"])
    start = time.monotonic()
    job = api("prompt", {"prompt": graph})["prompt_id"]
    print("Queued", job)
    while time.monotonic() - start < 1800:
        record = api("history/" + job).get(job)
        if record:
            if record["status"]["status_str"] != "success":
                raise RuntimeError(record["status"]["messages"])
            saved, = record["outputs"]["10"]["images"]
            path = data / "output" / saved["subfolder"] / saved["filename"]
            check_output(path)
            print(f"Completed in {time.monotonic() - start:.1f}s: {path.name}")
            return
        time.sleep(2)
    raise TimeoutError(job)


if __name__ == "__main__":
    run(json.loads(Path("/tmp/qwen.json").read_text()), Path("/data"))
