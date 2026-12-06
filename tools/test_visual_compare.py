"""The visual comparison must fail on an unreviewed change (AL1-SPEC-0014 T34) and pass on identical images."""

from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path

try:
    from PIL import Image
except ImportError:  # the gate's CI job installs Pillow; a bare local Python skips
    Image = None

sys.path.insert(0, str(Path(__file__).resolve().parent))


@unittest.skipIf(Image is None, "Pillow is not installed")
class VisualCompare(unittest.TestCase):
    def test_identical_passes_changed_missing_and_resized_fail(self):
        import visual_compare as vc
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            base, cand, diff = t / "b", t / "c", t / "d"
            for d in (base / "light", cand / "light"):
                d.mkdir(parents=True)
            img = Image.new("RGB", (100, 100), (246, 244, 250))
            img.save(base / "light" / "same.png"); img.save(cand / "light" / "same.png")
            img.save(base / "light" / "changed.png")
            changed = img.copy(); changed.paste((42, 41, 64), (0, 0, 10, 10)); changed.save(cand / "light" / "changed.png")
            img.save(base / "light" / "gone.png")
            img.resize((100, 101)).save(cand / "light" / "resized.png"); img.save(base / "light" / "resized.png")
            r = vc.compare(base, cand, diff, 0.002, 24)
            results = {e["image"]: e["result"] for e in r["images"]}
            self.assertEqual(results["light/same.png"], "passed")
            self.assertEqual(results["light/changed.png"], "changed")
            self.assertEqual(results["light/gone.png"], "missing candidate")
            self.assertTrue(results["light/resized.png"].startswith("size"))
            self.assertTrue((diff / "light" / "changed.png").exists())
            self.assertEqual(sorted(r["failed"]), ["light/changed.png", "light/gone.png", "light/resized.png"])


if __name__ == "__main__":
    unittest.main()
