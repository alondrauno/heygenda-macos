"""Negative fixtures for tools/design_lint.py (AL1-SPEC-0014 T02): the lint must refuse each injected defect.

    python3 -I -m unittest discover -s tools -p "test_*.py"
"""

from __future__ import annotations

import copy
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import design_lint as lint  # noqa: E402


class DesignLint(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.ds = lint.load()
        cls.theme = lint.THEME.read_text(encoding="utf-8")

    def test_repository_is_clean(self):
        self.assertEqual(lint.version_problems(self.ds), [])
        self.assertEqual(lint.palette_problems(self.ds, self.theme), [])
        self.assertEqual(lint.tag_problems(self.ds, self.theme), [])
        self.assertEqual(lint.source_problems(self.ds), [])

    def test_palette_value_off_token_is_refused(self):
        bad = self.theme.replace("text: Color(hex: 0x2A2940)", "text: Color(hex: 0x2A2941)", 1)
        self.assertNotEqual(bad, self.theme)
        self.assertTrue(any("text is #2A2941" in p for p in lint.palette_problems(self.ds, bad)))

    def test_unmapped_field_and_bare_exception_are_refused(self):
        ds = copy.deepcopy(self.ds)
        del ds["map"]["palettes"]["desktop"]["hover"]
        ds["map"]["palettes"]["desktop"]["event"]["light"] = {"value": "#3657D6", "reason": ""}
        problems = lint.palette_problems(ds, self.theme)
        self.assertTrue(any("hover" in p and "not in design/token-map.json" in p for p in problems))
        self.assertTrue(any("needs its reason" in p for p in problems))

    def test_candidate_token_is_refused(self):
        ds = copy.deepcopy(self.ds)
        ds["tokens"]["color"]["hover"]["status"] = "candidate"
        self.assertTrue(any("not approved" in p for p in lint.palette_problems(ds, self.theme)))

    def test_low_contrast_is_refused(self):
        ds = copy.deepcopy(self.ds)
        ds["map"]["contrast"]["text"].append(["muted", "selected"])
        ds["map"]["contrast"]["text"].append(["hover", "panel"])
        self.assertTrue(any("hover on panel" in p for p in lint.palette_problems(ds, self.theme)))

    def test_tag_outside_shared_palette_is_refused(self):
        bad = self.theme.replace("0xEF6B6B", "0xFF8A80", 1)
        self.assertTrue(any("tag red (dark)" in p for p in lint.tag_problems(self.ds, bad)))

    def test_literals_and_gradients_elsewhere_are_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            target = root / "HeyGendaKit" / "Sources" / "HeyGendaUI"
            target.mkdir(parents=True)
            shutil.copy(lint.THEME, target / "Theme.swift")
            (target / "Bad.swift").write_text(
                "let a = Color(hex: 0x123456)\n"
                "let b = Text(\"x\").foregroundStyle(.white)\n"
                "let c = isDark ? Color.black : p.text\n"
                "let d = LinearGradient(colors: [p.text, p.muted], startPoint: .top, endPoint: .bottom)\n"
                "let e = Text(\"Color(hex: 0x1) in a string is fine\")  // .white in a comment is fine\n"
                "let f = p.text.opacity(0.5); let g = Color.clear\n", encoding="utf-8")
            problems = lint.source_problems(self.ds, root)
            lines = sorted({p.split(":")[1] for p in problems if p.startswith("HeyGendaKit/Sources/HeyGendaUI/Bad.swift")})
            self.assertEqual(lines, ["1", "2", "3", "4"], problems)
            self.assertFalse(any("Theme.swift" in p for p in problems), problems)


if __name__ == "__main__":
    unittest.main()
