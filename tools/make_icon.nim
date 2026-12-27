## Renders the app icon: assets/icon.svg, icon.png, icon.ico (Windows) and
## AppIcon.icns (macOS). Runs on any OS.
##
##   nim r -d:release tools/make_icon.nim [output folder]
##
## Every shape is a distance function, which gives each pixel its exact edge
## coverage without supersampling.

import std/[math, os, strformat]
import logo, png

proc roundedSquare(x, y, left, top: float): float =
  ## Distance to the edge of the icon's body placed at (left, top); negative inside.
  const half = body / 2
  let dx = abs(x - left - half) - (half - radius)
  let dy = abs(y - top - half) - (half - radius)
  hypot(max(dx, 0), max(dy, 0)) + min(max(dx, dy), 0) - radius

proc pulseLine(x, y: float): float =
  ## Distance to the edge of the stroke, with round caps and joins.
  result = Inf
  for i in 1 .. pulse.high:
    let (a, b) = (pulse[i - 1], pulse[i])
    let (dx, dy) = (b.x - a.x, b.y - a.y)
    let t = clamp(((x - a.x) * dx + (y - a.y) * dy) / (dx * dx + dy * dy), 0, 1)
    result = min(result, hypot(x - a.x - t * dx, y - a.y - t * dy))
  result -= strokeWidth / 2

proc coverage(distance: float): float = clamp(0.5 - distance, 0, 1)

proc blurred(mask: seq[float]; size: int; sigma: float): seq[float] =
  ## Gaussian blur of a square mask, one axis at a time.
  let reach = int(ceil(3 * sigma))
  var kernel = newSeq[float](2 * reach + 1)
  for i in 0 .. kernel.high: kernel[i] = exp(-0.5 * ((i - reach).float / sigma) ^ 2)
  let total = sum(kernel)
  result = mask
  for step in [1, size]:                  # along rows, then along columns
    let src = result
    let other = size + 1 - step           # the step across them: size, then 1
    for line in 0 ..< size:
      for i in 0 ..< size:
        var v = 0.0
        for k in max(0, i - reach) .. min(size - 1, i + reach):
          v += src[line * other + k * step] * kernel[k - i + reach]
        result[line * other + i * step] = v / total

proc render(): Image =
  result = initImage(canvas)
  var shadow = newSeq[float](canvas * canvas)
  for i in 0 ..< shadow.len:
    let (x, y) = (float(i mod canvas) + 0.5, float(i div canvas) + 0.5)
    shadow[i] = coverage(roundedSquare(x, y, inset, inset + shadowOffset)) * shadowAlpha
  shadow = blurred(shadow, canvas, shadowBlur)

  for i, px in result.data.mpairs:
    let (x, y) = (float(i mod canvas) + 0.5, float(i div canvas) + 0.5)
    let square = coverage(roundedSquare(x, y, inset, inset))
    let line = coverage(pulseLine(x, y))
    let t = clamp((x + y - 2 * inset) / (2 * body), 0, 1)      # along the diagonal
    let alpha = square + shadow[i] * (1 - square)              # the shadow is black
    if alpha == 0: continue
    for c, (a, b) in [(top.r, bottom.r), (top.g, bottom.g), (top.b, bottom.b)]:
      let gradient = a.float + (b - a).float * t
      px[c] = toByte(gradient * square / alpha * (1 - line) + 255 * line)
    px[3] = toByte(alpha * 255)

proc ico(icon: Image): string =
  ## A directory of PNGs, which Windows has read since Vista.
  const sizes = [16, 32, 48, 64, 128, 256]
  proc le(v, bytes: int): string =
    for i in 0 ..< bytes: result.add char(v shr (8 * i) and 0xff)
  result = le(0, 2) & le(1, 2) & le(sizes.len, 2)
  var images = ""
  for size in sizes:
    let data = encodePng(icon.resized(size))
    result.add le(size and 0xff, 1) & le(size and 0xff, 1)     # 256 is written as 0
    result.add le(0, 2) & le(1, 2) & le(32, 2) & le(data.len, 4)
    result.add le(6 + 16 * sizes.len + images.len, 4)
    images.add data
  result.add images

proc argb(img: Image): string =
  ## What macOS wants for the two smallest sizes: the four channels one after
  ## the other, each run-length encoded.
  result = "ARGB"
  for c in [3, 0, 1, 2]:
    var i = 0
    var literal = ""
    template flush() =
      if literal.len > 0:
        result.add char(literal.len - 1) & literal
        literal = ""
    while i < img.data.len:
      var n = 1
      while n < 130 and i + n < img.data.len and img.data[i + n][c] == img.data[i][c]: inc n
      if n >= 3:
        flush()
        result.add char(n + 125) & char(img.data[i][c])
        i += n
      else:
        literal.add char(img.data[i][c])
        if literal.len == 128: flush()
        inc i
    flush()

proc icns(icon: Image): string =
  var entries = ""
  proc add(kind, data: string) = entries.add kind & be32(data.len + 8) & data
  add "ic04", argb(icon.resized(16))
  add "ic05", argb(icon.resized(32))
  # Points by scale: 16@2x, 32@2x, 128, 128@2x, 256, 256@2x, 512, 512@2x.
  for (kind, size) in {"ic11": 32, "ic12": 64, "ic07": 128, "ic13": 256, "ic08": 256,
                       "ic14": 512, "ic09": 512, "ic10": 1024}:
    add kind, encodePng(if size == icon.size: icon else: icon.resized(size))
  "icns" & be32(entries.len + 8) & entries

when isMainModule:
  let dir = if paramCount() > 0: paramStr(1) else: assetsDir
  createDir(dir)
  let icon = render()
  for (name, data) in {
      "icon.svg": svgDocument(128, 128, &"0 0 {canvas} {canvas}", svgShapes()),
      "icon.png": encodePng(icon), "icon.ico": ico(icon), "AppIcon.icns": icns(icon)}:
    writeFile(dir / name, data)
    echo "wrote ", dir / name
