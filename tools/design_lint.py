"""Design-system checks for HeyGendaKit, shared by heygenda-macos and heygenda-ios (AL1-SPEC-0014 §11.3;
heygenda-strategy quality/UI-QUALITY-GATE.md).

- Every Palette in HeyGendaKit/Sources/HeyGendaUI/Theme.swift (desktopLight, desktopDark, phoneLight, phoneDark)
  defines every field, and each value equals what design/token-map.json says: a design-system token of the pinned
  version or a reasoned exception.
- The tag palette in Palette.tag(_:) equals the map's (shared with Windows, Web and Android).
- The pairs drawn on each other meet WCAG contrast in every palette (text 4.5:1, non-text 3:1); tags 3:1 on the panel.
- No color literals or gradients elsewhere in the Swift sources unless a sourceExceptions entry with a reason covers
  the line.
- The pinned token files carry the version in design/DESIGN_SYSTEM_VERSION.

    python3 -I tools/design_lint.py      # exit 1 with a list of problems
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
THEME = ROOT / "HeyGendaKit" / "Sources" / "HeyGendaUI" / "Theme.swift"
SOURCES = ("HeyGendaKit/Sources", "App", "Sources")
PALETTE = re.compile(r"public static let (\w+) = Palette\((.*?)isDark: (true|false)\)", re.S)
FIELD = re.compile(r"(\w+): Color\(hex: 0x([0-9A-Fa-f]{6})\)")
DECLARED = re.compile(r"public let (\w+): Color\b")
TAG = re.compile(r'case "(\w+)": return Color\(hex: isDark \? 0x([0-9A-Fa-f]{6}) : 0x([0-9A-Fa-f]{6})\)')
NAMED = r"white|black|red|blue|green|orange|yellow|purple|pink|gray|grey|indigo|teal|mint|cyan|brown"
LITERAL = re.compile(
    r"Color\((?:hex|hexString|red|white|\.sRGB|\.displayP3)\b|NSColor\(|UIColor\(|CGColor\(|#colorLiteral"
    rf"|(?<![\w.])(?:Color|NSColor|UIColor)\.(?:{NAMED})\b|[(?:,]\s*\.(?:{NAMED})\b(?!\w)"
)
GRADIENT = re.compile(r"(?:Linear|Radial|Angular|Elliptical)Gradient\b|CGGradient|draw(?:Linear|Radial)Gradient")


def load(root: Path = ROOT) -> dict:
    return {
        "version": (root / "design" / "DESIGN_SYSTEM_VERSION").read_text(encoding="utf-8").strip(),
        "tokens": json.loads((root / "design" / "tokens" / "colors.json").read_text(encoding="utf-8")),
        "map": json.loads((root / "design" / "token-map.json").read_text(encoding="utf-8")),
    }


def resolve(ref, theme: str, ds: dict, name: str) -> str:
    """#RRGGBB for a map entry in one theme. Raises ValueError for unknown, unapproved or bare exceptions."""
    if isinstance(ref, dict):
        if "value" in ref:
            if len(str(ref.get("reason", ""))) < 10:
                raise ValueError(f"{name}: an exception needs its reason")
            return ref["value"].upper()
        if theme not in ref:
            raise ValueError(f"{name}: no value for the {theme} theme")
        return resolve(ref[theme], theme, ds, name)
    token, _, forced = str(ref).partition(".")
    entry = ds["tokens"]["color"].get(token)
    if entry is None:
        raise ValueError(f"{name}: unknown design token {token}")
    if entry.get("status") != "approved":
        raise ValueError(f"{name}: {token} is {entry.get('status')}, not approved")
    return entry[forced or theme].upper()


def _lum(hex_color: str) -> float:
    h = hex_color.lstrip("#")[-6:]
    rgb = [int(h[i:i + 2], 16) / 255 for i in (0, 2, 4)]
    lin = [c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4 for c in rgb]
    return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2]


def contrast(a: str, b: str) -> float:
    hi, lo = sorted((_lum(a), _lum(b)), reverse=True)
    return (hi + 0.05) / (lo + 0.05)


def palettes(theme_swift: str) -> dict[str, tuple[str, dict[str, str]]]:
    """name -> (light|dark, field -> #RRGGBB)."""
    out = {}
    for m in PALETTE.finditer(theme_swift):
        out[m.group(1)] = ("dark" if m.group(3) == "true" else "light",
                           {f: "#" + v.upper() for f, v in FIELD.findall(m.group(2))})
    return out


def palette_problems(ds: dict, theme_swift: str) -> list[str]:
    out = []
    maps = ds["map"]["palettes"]
    declared = [f for f in DECLARED.findall(theme_swift)]
    found = palettes(theme_swift)
    expected = {"desktopLight", "desktopDark", "phoneLight", "phoneDark"}
    if set(found) != expected:
        out.append(f"Theme.swift palettes are {sorted(found)}, expected {sorted(expected)} (each field as Color(hex: 0x…))")
    for name, (theme, fields) in sorted(found.items()):
        family = "desktop" if name.startswith("desktop") else "phone"
        m = maps.get(family)
        if isinstance(m, str):  # "phone": "desktop" reuses the desktop mapping
            m = maps.get(m)
        if not isinstance(m, dict):
            out.append(f"design/token-map.json has no palette mapping for {family}")
            continue
        for f in declared:
            if f not in fields:
                out.append(f"{name}: {f} is not a Color(hex: 0x…) value (use a token value so the lint can check it)")
        for f, value in fields.items():
            if f not in m:
                out.append(f"{name}: {f} {value} is not in design/token-map.json (map it to a token or a reasoned exception)")
                continue
            try:
                want = resolve(m[f], theme, ds, f"{family}.{f}")
            except ValueError as e:
                out.append(str(e))
                continue
            if want != value:
                out.append(f"{name}: {f} is {value}, the design system gives {want}")
        for f in m:
            if not f.startswith("$") and f not in declared:
                out.append(f"design/token-map.json maps {family}.{f}, which Palette no longer declares")
        for kind, minimum in (("text", 4.5), ("nonText", 3.0)):
            for fg, bg in ds["map"]["contrast"][kind]:
                if fg in fields and bg in fields:
                    ratio = contrast(fields[fg], fields[bg])
                    if ratio < minimum:
                        out.append(f"{name}: {fg} on {bg} is {ratio:.2f}:1, needs {minimum}:1")
    return out


def tag_problems(ds: dict, theme_swift: str) -> list[str]:
    out = []
    want = ds["map"]["tags"]
    found = {name: {"dark": "#" + d.upper(), "light": "#" + l.upper()} for name, d, l in TAG.findall(theme_swift)}
    names = {k for k in want["light"]}
    if set(found) != names:
        out.append(f"Palette.tag(_:) defines {sorted(found)}, the shared tag palette has {sorted(names)}")
    pal = palettes(theme_swift)
    for name, values in found.items():
        for theme in ("light", "dark"):
            w = want[theme].get(name, "").upper()
            if w and values[theme] != w:
                out.append(f"tag {name} ({theme}) is {values[theme]}, the shared palette gives {w}")
            for pname, (ptheme, fields) in pal.items():
                if ptheme == theme and "panel" in fields and contrast(values[theme], fields["panel"]) < 3.0:
                    out.append(f"tag {name} on {pname} panel is below 3:1")
    return out


def _skipped_spans(theme_swift: str) -> list[tuple[int, int]]:
    """Line ranges of Theme.swift that the palette and tag checks cover (1-based, inclusive)."""
    spans = []
    for m in list(PALETTE.finditer(theme_swift)) + list(TAG.finditer(theme_swift)):
        spans.append((theme_swift.count("\n", 0, m.start()) + 1, theme_swift.count("\n", 0, m.end()) + 1))
    # Color(hex:) and Color(hexString:) are defined in Theme.swift's extension, not used there as literals.
    for m in re.finditer(r"public extension Color \{.*?\n\}", theme_swift, re.S):
        spans.append((theme_swift.count("\n", 0, m.start()) + 1, theme_swift.count("\n", 0, m.end()) + 1))
    return spans


def source_problems(ds: dict, root: Path = ROOT) -> list[str]:
    out = []
    exceptions = ds["map"].get("sourceExceptions", [])
    for e in exceptions:
        if len(e.get("reason", "")) < 10:
            out.append(f"sourceExceptions {e.get('file')}: needs its reason")
    theme = root / "HeyGendaKit" / "Sources" / "HeyGendaUI" / "Theme.swift"
    spans = _skipped_spans(theme.read_text(encoding="utf-8")) if theme.exists() else []
    files = sorted(p for d in SOURCES if (root / d).is_dir() for p in (root / d).rglob("*.swift") if ".build" not in p.parts)
    for path in files:
        rel = path.relative_to(root).as_posix()
        for n, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if path == theme and any(a <= n <= b for a, b in spans):
                continue
            code = re.sub(r'"(?:[^"\\]|\\.)*"', '""', line).split("//")[0]
            for pattern, what in ((LITERAL, "color literal"), (GRADIENT, "gradient (not part of the design system, L15)")):
                hit = pattern.search(code)
                if hit and not any(e.get("file") == rel and e.get("contains", "\0") in line for e in exceptions):
                    out.append(f"{rel}:{n}: {what} {hit.group(0).strip()} (use a Palette field, or list a reasoned exception)")
    return out


def version_problems(ds: dict) -> list[str]:
    v = ds["tokens"].get("$version")
    return [] if v == ds["version"] else [f"design/tokens/colors.json is {v}, DESIGN_SYSTEM_VERSION says {ds['version']}"]


def main() -> int:
    ds = load()
    theme_swift = THEME.read_text(encoding="utf-8")
    problems = version_problems(ds) + palette_problems(ds, theme_swift) + tag_problems(ds, theme_swift) + source_problems(ds)
    for p in problems:
        print(p)
    print(f"design lint: {len(problems)} problem(s), design system {ds['version']}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
