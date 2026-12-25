"""Generate a deterministic input and verify the color edit at any square size."""
import argparse
from pathlib import Path

from PIL import Image, ImageDraw, ImageStat


def create(path):
    image = Image.new("RGB", (512, 512), "white")
    ImageDraw.Draw(image).ellipse((128, 128, 383, 383), fill="red")
    image.save(path)


def check(path):
    with Image.open(path) as image:
        rgb = image.convert("RGB")
    size, height = rgb.size
    if size != height:
        raise ValueError("Expected a square image")
    corner = size // 8
    for x in (0, size - corner):
        for y in (0, size - corner):
            if min(ImageStat.Stat(rgb.crop((x, y, x + corner, y + corner))).mean) < 220:
                raise ValueError("Expected a white background")
    mid = size // 2
    for axis in (0, 1):
        blue = []
        for i in range(size):
            r, g, b = rgb.getpixel((mid, i) if axis else (i, mid))
            if b > r + 50 and b > g + 30:
                blue.append(i)
        if (not blue or abs(len(blue) - mid) > size * 0.05 or
                abs(blue[0] - size / 4) > size * 0.05 or
                abs(blue[-1] - 3 * size / 4) > size * 0.05):
            raise ValueError(f"Expected a centered blue circle half the frame width, got {len(blue)} blue pixels")
        print("Blue span", blue[0], blue[-1])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("create", "check"))
    parser.add_argument("file", type=Path)
    args = parser.parse_args()
    (create if args.action == "create" else check)(args.file)
