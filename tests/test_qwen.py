"""Exercise the API client offline with simulated ComfyUI replies."""
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from PIL import Image, ImageDraw

import qwen


class QwenTest(unittest.TestCase):
    def setUp(self):
        root = Path(__file__).resolve().parents[1]
        self.graph = json.loads((root / "workflows/qwen-edit-api.json").read_text())
        self.nodes = {node["class_type"]: {} for node in self.graph.values()}
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.data = Path(tmp.name)
        (self.data / "input").mkdir()
        (self.data / "output").mkdir()

    def test_success(self):
        size = self.graph["7"]["inputs"]["width"]
        image = Image.new("RGB", (size, size), "white")
        ImageDraw.Draw(image).ellipse((size//4, size//4, 3*size//4, 3*size//4), fill="blue")
        image.save(self.data / "output/edit.png")
        output = {"images": [{"filename": "edit.png", "subfolder": ""}]}
        record = {"status": {"status_str": "success"}, "outputs": {"10": output}}
        with patch.object(qwen, "api", side_effect=[
            self.nodes, {"devices": []}, {"prompt_id": "test"}, {"test": record}
        ]) as api:
            qwen.run(self.graph, self.data)
            api.assert_any_call("prompt", {"prompt": self.graph})
            api.assert_called_with("history/test")
        with Image.open(self.data / "input" / self.graph["4"]["inputs"]["image"]) as src:
            self.assertEqual(src.getpixel((256, 256)), (255, 0, 0))

    def test_missing_loader(self):
        del self.nodes["CLIPLoaderGGUF"]
        with patch.object(qwen, "api", return_value=self.nodes) as api:
            with self.assertRaisesRegex(RuntimeError, "CLIPLoaderGGUF"):
                qwen.run(self.graph, self.data)
            api.assert_called_once_with("object_info")

    def test_job_failure(self):
        record = {"status": {"status_str": "error", "messages": ["CUDA OOM"]}}
        with patch.object(qwen, "api", side_effect=[
            self.nodes, {"devices": []}, {"prompt_id": "test"}, {"test": record}
        ]), self.assertRaisesRegex(RuntimeError, "CUDA OOM"):
            qwen.run(self.graph, self.data)

    def test_unchanged_circle(self):
        path = self.data / "unchanged.png"
        qwen.fixture(path)
        with self.assertRaisesRegex(ValueError, "not blue"):
            qwen.check_output(path)

    def test_wrong_background(self):
        path = self.data / "background.png"
        image = Image.new("RGB", (512, 512), "black")
        ImageDraw.Draw(image).ellipse((128, 128, 383, 383), fill="blue")
        image.save(path)
        with self.assertRaisesRegex(ValueError, "background"):
            qwen.check_output(path)

    def test_blank(self):
        path = self.data / "blank.png"
        Image.new("RGB", (512, 512)).save(path)
        with self.assertRaisesRegex(ValueError, "blank"):
            qwen.check_output(path)


if __name__ == "__main__":
    unittest.main()
