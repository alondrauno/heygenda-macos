"""Brand assets of the app are the generated D-027 assets (AL1-SPEC-0026 BRAND-10, AL1-SPEC-0024 §3).

The app icon (.icns copied into the bundle by scripts/build-app.sh, the Dock icon), the in-app bird and the README logos must be byte-identical to heygenda-strategy
04-design/brand/generated (MANIFEST.json, built by build_brand_assets.py from the approved bird). Never redraw,
recolor or substitute them: regenerate in heygenda-strategy and copy, then update the hashes here. Standard library
only (runs in the ui-gate job and on Windows).
"""

from __future__ import annotations

import hashlib
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# Path in this repository -> generated asset (heygenda-strategy 04-design/brand/generated) and its sha256.
PINNED = {
    "App/AppIcon.icns": ("macos/AppIcon.icns", "c9a94e4cf6cf0d54a612b7f222decfd2a5481a7434e05fb25ad7b0cb4e24e38c"),
    "HeyGendaKit/Sources/HeyGendaUI/Resources/Images/heygenda_logo.png": ("symbol/heygenda-symbol-256.png", "a71a3a03685bc055202ca2663451be14be925cc378e61a515d2963665dfba49a"),
    "docs/images/heygenda-logo-64.png": ("symbol/heygenda-symbol-64.png", "14d30fd051f794d972611c97a791a7e22e6be748bdec9980974d7cf881ea6007"),
    "docs/images/heygenda-logo-512.png": ("symbol/heygenda-symbol-512.png", "f051ca69e712911af49fde4f3e42035b5f6bcaa7c95584bd8b80f084cee08994"),
    "docs/images/heygenda-logo-1024.png": ("symbol/heygenda-symbol-1024.png", "b5d842124ee37397dbf0753465222a0a7b76cf1087eacaf4670ae542bf04869e"),
}


class BrandAssetsTest(unittest.TestCase):
    def test_assets_are_the_generated_d027_assets(self) -> None:
        for rel, (source, digest) in PINNED.items():
            with self.subTest(rel):
                path = ROOT / rel
                self.assertTrue(path.is_file(), f"{rel} is missing")
                self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), digest, f"{rel} is not generated/{source}")

    def test_no_other_logo_or_banner_images(self) -> None:
        # Outdated artwork (the retired "Alondra" banner) must not come back next to the pinned assets.
        images = {p.relative_to(ROOT).as_posix() for p in (ROOT / "docs/images").glob("*.png")}
        self.assertEqual(images, {r for r in PINNED if r.startswith("docs/images/")})


if __name__ == "__main__":
    unittest.main()
