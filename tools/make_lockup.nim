## Renders the logo lockup, the app icon with the word "Loadline" to its right:
## assets/lockup.svg (dark text, for light backgrounds) and lockup-dark.svg.
##
##   nim r tools/make_lockup.nim [--font:PATH] [--out:DIR]
##
## The word is converted to outlines, so the SVGs look the same everywhere and
## need no font. It is set in Inter SemiBold (SIL Open Font License), which
## matches the system UI fonts the app uses, found among the installed fonts
## unless --font names a file.

import std/[os, parseopt, strformat, strutils, unicode]
import logo, opentype

const
  word = "Loadline"
  fontFile = "Inter-SemiBold.otf"
  # Layout on the icon's grid.
  bodyEnd = inset + body
  capHeight = 0.46 * body           # of the word, next to the icon
  gap = 0.30 * body                 # icon to word
  tracking = -0.01                  # em, slightly tight at display size
  margin = 40                       # around the drawing; room for the shadow
  shadowRoom = 70                   # the shadow reaches below the body

proc findFont(): string =
  let home = getHomeDir()
  for dir in [home / "Library/Fonts", "/Library/Fonts", home / ".local/share/fonts",
              "/usr/share/fonts", home / "AppData/Local/Microsoft/Windows/Fonts",
              "C:/Windows/Fonts"]:
    for path in walkDirRec(dir):
      if path.extractFilename == fontFile: return path
  quit fontFile & " not found; install Inter (https://rsms.me/inter/) or pass --font:PATH"

proc wordmark(font: Font): tuple[path: string; width: float] =
  ## The word as one SVG path, `capHeight` tall, with its baseline at y = 0 and
  ## the left edge of its ink at x = 0.
  let scale = capHeight / font.capHeight.float
  var
    placed: seq[tuple[x: float; outline: seq[Segment]]]
    pen = 0.0
    previous = -1
    (left, right) = (Inf, -Inf)
  for r in word.runes:
    let glyph = font.glyph(r)
    if previous >= 0:
      pen += font.advance(previous).float + font.kerning(previous, glyph).float +
             tracking * font.unitsPerEm.float
    placed.add (pen, font.outline(glyph))
    # Inter has points at the extremes of its curves, so points bound the ink.
    for segment in placed[^1].outline:
      for p in segment.points:
        left = min(left, pen + p.x)
        right = max(right, pen + p.x)
    previous = glyph

  for (x, outline) in placed:
    var last: tuple[x, y: float]
    for segment in outline:
      var coords: seq[string]
      for p in segment.points:        # fonts are y-up, SVG is y-down
        coords.add num((x + p.x - left) * scale, 1)
        coords.add num(-p.y * scale, 1)
      result.path.add case segment.kind
        of skMove: "M" & coords.join(" ")
        of skCurve: "C" & coords.join(" ")
        of skClose: "Z"
        of skLine:
          if segment.points[0].x == last.x: "V" & coords[1]
          elif segment.points[0].y == last.y: "H" & coords[0]
          else: "L" & coords.join(" ")
      if segment.points.len > 0: last = segment.points[^1]
  result.width = (right - left) * scale

proc lockup(path: string; width: float; color: string): string =
  const
    x = bodyEnd + gap
    baseline = (inset + bodyEnd) / 2 + capHeight / 2     # capitals centered on the icon
    origin = inset - margin
    viewHeight = bodyEnd + shadowRoom - origin
    height = 128                                         # default size, like icon.svg
  let viewWidth = x + width + margin - origin
  svgDocument(int(height.float * viewWidth / viewHeight + 0.5), height,
              &"{origin} {origin} {viewWidth:.1f} {viewHeight}",
              svgShapes() & &"""
  <path transform="translate({x:.1f} {baseline:.1f})" fill="{color}" d="{path}"/>
""")

when isMainModule:
  var (fontPath, dir) = ("", assetsDir)
  for kind, key, value in getopt():
    case key
    of "font": fontPath = value
    of "out": dir = value
    else: quit "usage: make_lockup [--font:PATH] [--out:DIR]"
  if fontPath.len == 0: fontPath = findFont()
  createDir(dir)
  let (path, width) = wordmark(parseFont(readFile(fontPath)))
  for (name, color) in {"lockup.svg": "#111827", "lockup-dark.svg": "#e8ebf1"}:   # the UI's --text
    writeFile(dir / name, lockup(path, width, color))
    echo "wrote ", dir / name
