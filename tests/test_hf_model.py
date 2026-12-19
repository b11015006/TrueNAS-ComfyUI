"""Exercise the one-shot downloader with a disposable, offline HF cache."""
import contextlib
import io
import os
from pathlib import Path
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from scripts import hf_model as model

REPO = "test/weights"
FILE = "loras/test.safetensors"
REV = "a" * 40


class ModelTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.data = Path(tmp.name) / "huggingface"
        self.data.mkdir()
        self.home = self.data
        (self.home / "models").mkdir()
        root = self.home / "hub/models--test--weights"
        self.blob = root / "blobs" / ("b" * 64)
        self.blob.parent.mkdir(parents=True)
        header = b'{"x":{"dtype":"F32","shape":[1],"data_offsets":[0,4]}}'
        header += b" " * (-len(header) % 8)
        self.blob.write_bytes(struct.pack("<Q", len(header)) + header + bytes(4))
        self.blob.chmod(0o644)
        snapshot = root / "snapshots" / REV / FILE
        snapshot.parent.mkdir(parents=True)
        snapshot.symlink_to(os.path.relpath(self.blob, snapshot.parent))
        config = patch.multiple(model, HUB=self.home / "hub", MODELS=self.data / "models",
                                IMAGE=os.getenv("TEST_IMAGE", "truenas-comfyui:local"))
        config.start()
        self.addCleanup(config.stop)

    def test_offline(self):
        args = model.parse_args([f"https://huggingface.co/{REPO}/resolve/{REV}/{FILE}", "--offline"])
        blob = model.fetch(args)
        self.assertEqual(blob, self.blob)
        for status in ["Linked", "Already linked"]:
            self.assertEqual(model.publish(blob, args.category, args.name), status)
        self.assertTrue((self.data / "models" / FILE).samefile(blob))

    def test_conflicts(self):
        out = self.data / "models/loras/test.safetensors"
        out.parent.mkdir()
        out.write_text("keep")
        with self.assertRaises(ValueError):
            model.publish(self.blob, "loras", out.name)
        self.assertEqual(out.read_text(), "keep")
        (self.data / "models/vae").symlink_to(self.home)
        with self.assertRaises(OSError):
            model.publish(self.blob, "vae", out.name)
        self.assertFalse((self.home / out.name).exists())

    def test_bad_input(self):
        for args in [[REPO, "vae/../x.safetensors"], [REPO, "loras/x.pkl"],
                     [REPO, FILE, "--name", "../replace.safetensors"],
                     ["https://example.com/test/weights/blob/main/" + FILE]]:
            with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                model.parse_args(args)


if __name__ == "__main__":
    unittest.main()
