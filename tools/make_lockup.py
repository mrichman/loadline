# /// script
# requires-python = ">=3.10"
# dependencies = ["pillow>=10", "fonttools>=4.50"]
# ///
"""Render the logo lockup: the app icon with the word "Loadline" to its right.

    uv run tools/make_lockup.py [--font PATH]

Writes assets/lockup.svg (dark text, for light backgrounds) and
assets/lockup-dark.svg (light text, for dark backgrounds). The icon is the
same drawing as assets/icon.svg (shared code in make_icon.py). The word is
converted to outlines, so the SVGs look the same everywhere and need no
font. The font is Inter SemiBold (SIL Open Font License), which matches the
system UI fonts the app uses; it's found among the installed fonts unless
--font names a file.
"""

import argparse
import sys
from pathlib import Path

from fontTools.pens.boundsPen import BoundsPen
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont

sys.path.insert(0, str(Path(__file__).resolve().parent))
from make_icon import ASSETS, svg_parts

WORD = "Loadline"
FONT_FILE = "Inter-SemiBold.otf"
FONT_DIRS = [
    Path.home() / "Library/Fonts",
    Path("/Library/Fonts"),
    Path.home() / ".local/share/fonts",
    Path("/usr/share/fonts"),
    Path.home() / "AppData/Local/Microsoft/Windows/Fonts",
    Path("C:/Windows/Fonts"),
]
COLORS = {"lockup.svg": "#111827", "lockup-dark.svg": "#e8ebf1"}  # the UI's --text

# Layout on the icon's 1024 px grid, where the icon body spans 100..924.
BODY_TOP, BODY_BOTTOM, BODY_RIGHT = 100, 924, 924
CAP_HEIGHT = 0.46 * (BODY_BOTTOM - BODY_TOP)  # wordmark cap height vs. icon
GAP = 0.30 * (BODY_BOTTOM - BODY_TOP)  # icon to wordmark
TRACKING = -0.01  # em, slightly tight at display size
MARGIN = 40  # around the drawing; room for the shadow
SHADOW_ROOM = 70  # the icon's shadow reaches below the body


def find_font(name: str) -> Path:
    for d in FONT_DIRS:
        if d.is_dir():
            for p in d.rglob(name):
                return p
    sys.exit(f"{name} not found; install Inter (https://rsms.me/inter/) or pass --font")


def pair_kerning(tt: TTFont):
    """Kerning from the font's GPOS 'kern' feature (pair adjustment lookups,
    including ones wrapped in extension lookups), as f(left, right) -> units.
    A plain word in Latin needs nothing more than this from a shaper."""
    gpos = tt["GPOS"].table if "GPOS" in tt else None
    if gpos is None or gpos.FeatureList is None:
        return lambda left, right: 0
    lookups = sorted(
        {
            i
            for fr in gpos.FeatureList.FeatureRecord
            if fr.FeatureTag == "kern"
            for i in fr.Feature.LookupListIndex
        }
    )
    subtables = []
    for i in lookups:
        lookup = gpos.LookupList.Lookup[i]
        group = []
        for st in lookup.SubTable:
            if lookup.LookupType == 9:
                if st.ExtensionLookupType != 2:
                    continue
                st = st.ExtSubTable
            elif lookup.LookupType != 2:
                continue
            group.append(st)
        subtables.append(group)

    def kern(left: str, right: str) -> float:
        total = 0
        for group in subtables:  # each lookup applies once: first matching subtable
            for st in group:
                if left not in st.Coverage.glyphs:
                    continue
                if st.Format == 1:
                    ps = st.PairSet[st.Coverage.glyphs.index(left)]
                    rec = next(
                        (r for r in ps.PairValueRecord if r.SecondGlyph == right), None
                    )
                    if rec is None:
                        continue
                    total += getattr(rec.Value1, "XAdvance", 0) or 0
                else:
                    c1 = st.ClassDef1.classDefs.get(left, 0)
                    c2 = st.ClassDef2.classDefs.get(right, 0)
                    total += (
                        getattr(
                            st.Class1Record[c1].Class2Record[c2].Value1, "XAdvance", 0
                        )
                        or 0
                    )
                break
        return total

    return kern


def wordmark(font_path: Path) -> tuple[str, float, float]:
    """The word as one SVG path scaled to CAP_HEIGHT, with its baseline at
    y=0 and its left edge at x=0. Returns (path, ink width, cap height)."""
    tt = TTFont(str(font_path))
    glyphs = tt.getGlyphSet()
    cmap = tt.getBestCmap()
    names = [cmap[ord(c)] for c in WORD]
    kern = pair_kerning(tt)
    upem = tt["head"].unitsPerEm
    cap = getattr(tt["OS/2"], "sCapHeight", 0) or 0.7 * upem
    scale = CAP_HEIGHT / cap

    # Pen positions in font units: advance + kerning + tracking between letters.
    xs, x = [], 0.0
    for i, name in enumerate(names):
        xs.append(x)
        if i + 1 < len(names):
            x += tt["hmtx"][name][0] + kern(name, names[i + 1]) + TRACKING * upem

    bounds = BoundsPen(glyphs)
    for name, x in zip(names, xs):
        glyphs[name].draw(TransformPen(bounds, (1, 0, 0, 1, x, 0)))
    xmin, _, xmax, _ = bounds.bounds

    # Flip y (fonts are y-up, SVG is y-down), scale, and start the ink at x=0.
    pen = SVGPathPen(glyphs, ntos=lambda v: f"{v:.1f}".rstrip("0").rstrip("."))
    for name, x in zip(names, xs):
        glyphs[name].draw(
            TransformPen(pen, (scale, 0, 0, -scale, (x - xmin) * scale, 0))
        )
    return pen.getCommands(), (xmax - xmin) * scale, cap * scale


def lockup(path: str, width: float, cap: float, color: str) -> str:
    defs, shapes = svg_parts()
    left = BODY_RIGHT + GAP
    baseline = (BODY_TOP + BODY_BOTTOM) / 2 + cap / 2  # caps centred on the icon
    x0, y0 = BODY_TOP - MARGIN, BODY_TOP - MARGIN
    vw = left + width + MARGIN - x0
    vh = BODY_BOTTOM + SHADOW_ROOM - y0
    h = 128  # default display height, like icon.svg
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{h * vw / vh:.0f}" height="{h}" viewBox="{x0:g} {y0:g} {vw:.1f} {vh:g}">
  <title>Loadline</title>
  <defs>
{defs}  </defs>
{shapes}  <path transform="translate({left:.1f} {baseline:.1f})" fill="{color}" d="{path}"/>
</svg>
"""


def main() -> None:
    ap = argparse.ArgumentParser(description="Render the Loadline logo lockup.")
    ap.add_argument(
        "--font", type=Path, help=f"font file (default: installed {FONT_FILE})"
    )
    ap.add_argument("--out", type=Path, default=ASSETS, help="output folder")
    args = ap.parse_args()
    font = args.font or find_font(FONT_FILE)
    path, width, cap = wordmark(font)
    args.out.mkdir(parents=True, exist_ok=True)
    for name, color in COLORS.items():
        (args.out / name).write_text(lockup(path, width, cap, color))
    print(f"wrote {', '.join(str(args.out / n) for n in COLORS)} ({font.name})")


if __name__ == "__main__":
    main()
