import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

from PIL import Image, ImageDraw

import inference
from fixtures import circle


class TestWorkflow(unittest.TestCase):
    def setUp(self):
        self.root = Path(__file__).resolve().parents[1]
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.dest = Path(temp.name)

    def workflow(self, name):
        return self.root / "workflows" / (name + "-api.json")

    def test_missing_loader(self):
        with self.assertRaisesRegex(ValueError, "UnetLoaderGGUF"):
            inference.validate(json.loads(self.workflow("qwen-edit").read_text()), {})

    def test_missing_file(self):
        nodes = {"Loader": {"input": {"required": {"clip_name": [["a"]]}}}}
        graph = {"1": {"class_type": "Loader", "inputs": {"clip_name": "b"}}}
        with self.assertRaisesRegex(ValueError, "unavailable clip_name b"):
            inference.validate(graph, nodes)

    def test_ambiguous_prompt(self):
        graph = json.loads(self.workflow("klein").read_text())
        with self.assertRaises(ValueError):
            inference.target(graph, {"CLIPTextEncode"})
        self.assertEqual(inference.target(graph, {"CLIPTextEncode"}, "5")["text"], "")

    @patch("inference.gpu_used", return_value=[100])
    @patch("inference.request")
    def test_submit(self, request, gpu):
        flow = self.workflow("qwen-edit")
        source = self.dest / "circle.png"
        circle.create(source)
        nodes = {n["class_type"]: {"input": {"required": {}}}
                 for n in json.loads(flow.read_text()).values()}
        history = {"test": {"status": {"status_str": "success"},
                            "outputs": {"45": {"images": [{"type": "output", "filename": "result.png"}]}}}}
        replies = [nodes, {"name": "unique.png"}, {"prompt_id": "test"}, history]
        request.side_effect = [Mock(**{"json.return_value": item}) for item in replies] + [
            Mock(content=source.read_bytes())]
        inference.run(SimpleNamespace(server="http://localhost", workflow=flow,
                                      prompt="Blue", prompt_node=None, input=source,
                                      input_node=None, output=self.dest, timeout=10))
        submitted = request.call_args_list[2].kwargs["json"]["prompt"]
        self.assertEqual(submitted["4"]["inputs"]["image"], "unique.png")
        self.assertEqual(submitted["5"]["inputs"]["prompt"], "Blue")
        self.assertEqual((self.dest / "test-0-result.png").read_bytes(), source.read_bytes())

    def test_fixture(self):
        path = self.dest / "out.png"
        circle.create(path)
        with self.assertRaises(ValueError):
            circle.check(path)
        for inset in (0, 128):
            image = Image.new("RGB", (512, 512), "white")
            ImageDraw.Draw(image).ellipse((inset, inset, 511-inset, 511-inset), fill="blue")
            image.save(path)
            if inset:
                circle.check(path)
            else:
                with self.assertRaises(ValueError):
                    circle.check(path)


if __name__ == "__main__":
    unittest.main()
