# /// script
# requires-python = ">=3.10"
# dependencies = ["pillow>=10"]
# ///
"""Render the app icon (assets/icon.png, assets/icon.ico, assets/icon.svg)
and, on macOS, assets/AppIcon.icns.

    uv run tools/make_icon.py

Draws at 4x and downsamples for smooth edges. The design matches the SVG
logo in src/ui/index.html: a flat indigo-to-violet rounded square with a
white pulse line. It follows Apple's icon grid (824 px body on a 1024 px canvas).
The SVG (used by the README) is the same drawing as vectors.
"""

import shutil
import subprocess
import tempfile
from itertools import pairwise
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
ASSETS = ROOT / "assets"
SS = 4  # supersampling factor
SIZE = 1024 * SS
BODY = 824 * SS
INSET = (SIZE - BODY) // 2
RADIUS = 185 * SS


TOP, BOTTOM = (129, 140, 248), (109, 40, 217)  # #818cf8 -> #6d28d9
# Pulse line, same path as the SVG logo (32x32 viewBox).
PULSE = [(5, 18), (10, 18), (13, 10), (17, 23), (20, 14), (22, 18), (27, 18)]
SHADOW_OFFSET, SHADOW_BLUR, SHADOW_ALPHA = 12, 18, 90  # 1x pixels, alpha 0-255


def lerp(a, b, t):
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))


def render() -> Image.Image:
    top, bottom = TOP, BOTTOM

    # Diagonal gradient, built small and scaled up (it's smooth anyway).
    g = Image.new("RGB", (256, 256))
    px = g.load()
    for y in range(256):
        for x in range(256):
            px[x, y] = lerp(top, bottom, (x + y) / 510)
    grad = g.resize((BODY, BODY), Image.BICUBIC)

    mask = Image.new("L", (BODY, BODY), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, BODY - 1, BODY - 1), RADIUS, fill=255)

    icon = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))

    # Soft drop shadow under the body.
    shadow = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    sm = Image.new("L", (SIZE, SIZE), 0)
    ImageDraw.Draw(sm).rounded_rectangle(
        (
            INSET,
            INSET + SHADOW_OFFSET * SS,
            INSET + BODY,
            INSET + BODY + SHADOW_OFFSET * SS,
        ),
        RADIUS,
        fill=SHADOW_ALPHA,
    )
    shadow.putalpha(sm.filter(ImageFilter.GaussianBlur(SHADOW_BLUR * SS)))
    icon.alpha_composite(shadow)

    body = Image.new("RGBA", (BODY, BODY))
    body.paste(grad, (0, 0))
    body.putalpha(mask)
    icon.alpha_composite(body, (INSET, INSET))

    scale = BODY / 32
    path = [(INSET + x * scale, INSET + y * scale) for x, y in PULSE]
    width = round(2.4 * scale)
    d = ImageDraw.Draw(icon)
    # Stamp discs along each segment: a stroke with round caps and joins,
    # which Pillow's thick lines don't draw cleanly.
    r = width / 2
    for (x0, y0), (x1, y1) in pairwise(path):
        steps = max(1, int(((x1 - x0) ** 2 + (y1 - y0) ** 2) ** 0.5 / (r / 8)))
        for i in range(steps + 1):
            x = x0 + (x1 - x0) * i / steps
            y = y0 + (y1 - y0) * i / steps
            d.ellipse((x - r, y - r, x + r, y + r), fill=(255, 255, 255, 255))

    return icon.resize((1024, 1024), Image.LANCZOS)


def hex_color(rgb) -> str:
    return "#" + "".join(f"{v:02x}" for v in rgb)


def svg_parts() -> tuple[str, str]:
    """The icon's SVG <defs> content and its shapes, on the 1024 px grid.
    Shared with tools/make_lockup.py so the lockup always matches the icon."""
    inset, body, radius = INSET // SS, BODY // SS, RADIUS // SS
    scale = body / 32
    points = " ".join(f"{inset + x * scale:g},{inset + y * scale:g}" for x, y in PULSE)
    defs = f"""    <linearGradient id="body" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="{hex_color(TOP)}"/>
      <stop offset="1" stop-color="{hex_color(BOTTOM)}"/>
    </linearGradient>
    <filter id="shadow" x="-10%" y="-10%" width="120%" height="125%">
      <feGaussianBlur stdDeviation="{SHADOW_BLUR}"/>
    </filter>
"""
    shapes = f"""  <rect x="{inset}" y="{inset + SHADOW_OFFSET}" width="{body}" height="{body}" rx="{radius}"
        fill="#000" fill-opacity="{SHADOW_ALPHA / 255:.3f}" filter="url(#shadow)"/>
  <rect x="{inset}" y="{inset}" width="{body}" height="{body}" rx="{radius}" fill="url(#body)"/>
  <polyline points="{points}" fill="none" stroke="#fff" stroke-width="{2.4 * scale:g}"
            stroke-linecap="round" stroke-linejoin="round"/>
"""
    return defs, shapes


def svg(display_size: int = 128) -> str:
    """The icon as SVG on the same 1024 px grid. `display_size` is its default
    rendered size (e.g. in the README); the viewBox keeps it sharp at any size."""
    defs, shapes = svg_parts()
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{display_size}" height="{display_size}" viewBox="0 0 1024 1024">
  <title>Loadline</title>
  <defs>
{defs}  </defs>
{shapes}</svg>
"""


def main() -> None:
    ASSETS.mkdir(exist_ok=True)
    icon = render()
    icon.save(ASSETS / "icon.png")
    icon.save(
        ASSETS / "icon.ico",
        sizes=[(16, 16), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)],
    )
    (ASSETS / "icon.svg").write_text(svg())
    print("wrote assets/icon.png, assets/icon.ico, assets/icon.svg")

    if shutil.which("iconutil"):
        with tempfile.TemporaryDirectory() as tmp:
            iconset = Path(tmp) / "AppIcon.iconset"
            iconset.mkdir()
            for base in (16, 32, 128, 256, 512):
                icon.resize((base, base), Image.LANCZOS).save(
                    iconset / f"icon_{base}x{base}.png"
                )
                icon.resize((base * 2, base * 2), Image.LANCZOS).save(
                    iconset / f"icon_{base}x{base}@2x.png"
                )
            subprocess.run(
                [
                    "iconutil",
                    "-c",
                    "icns",
                    str(iconset),
                    "-o",
                    str(ASSETS / "AppIcon.icns"),
                ],
                check=True,
            )
        print("wrote assets/AppIcon.icns")


if __name__ == "__main__":
    main()
