## Reads just enough of an OpenType font with CFF outlines (.otf) to set a word:
## character map, advance widths, pair kerning and glyph outlines.

import std/[strutils, tables, unicode]

type
  FontError* = object of CatchableError

  Font* = object
    data: string
    tables: Table[string, int]            # tag -> offset
    unitsPerEm*, capHeight*: int
    metrics: int                          # number of entries in hmtx
    charStrings, globalSubrs, localSubrs: Index

  Index = seq[Slice[int]]                 # byte range of each item

  SegmentKind* = enum skMove, skLine, skCurve, skClose
  Segment* = object
    kind*: SegmentKind
    points*: seq[tuple[x, y: float]]      ## 1, or 3 for a cubic curve

using f: Font

proc u8(f; at: int): int = f.data[at].ord
proc u16(f; at: int): int = f.u8(at) shl 8 or f.u8(at + 1)
proc i16(f; at: int): int = cast[int16](f.u16(at).uint16).int
proc u32(f; at: int): int = f.u16(at) shl 16 or f.u16(at + 2)

# ---------------------------------------------------------------- CFF

proc readIndex(f; at: int): tuple[items: Index; next: int] =
  let count = f.u16(at)
  if count == 0: return (@[], at + 2)
  let size = f.u8(at + 2)
  proc offset(i: int): int =
    for b in 0 ..< size: result = result shl 8 or f.u8(at + 3 + i * size + b)
  let base = at + 2 + (count + 1) * size
  for i in 0 ..< count: result.items.add base + offset(i) ..< base + offset(i + 1)
  result.next = base + offset(count)

proc readDict(f; range: Slice[int]): Table[int, seq[int]] =
  ## Integer operands by operator; two-byte operators are 1200 + the second
  ## byte. Real numbers are skipped: nothing here needs them.
  var operands: seq[int]
  var i = range.a
  while i <= range.b:
    let b = f.u8(i)
    inc i
    case b
    of 0 .. 21:
      var op = b
      if b == 12:
        op = 1200 + f.u8(i)
        inc i
      result[op] = operands
      operands.setLen 0
    of 28:
      operands.add f.i16(i)
      i += 2
    of 29:
      operands.add cast[int32](f.u32(i).uint32).int
      i += 4
    of 30:
      while (f.u8(i) and 0xf) != 0xf: inc i
      inc i
      operands.add 0
    of 32 .. 246: operands.add b - 139
    of 247 .. 250:
      operands.add (b - 247) * 256 + f.u8(i) + 108
      inc i
    of 251 .. 254:
      operands.add -(b - 251) * 256 - f.u8(i) - 108
      inc i
    else: raise newException(FontError, "bad CFF dictionary")

proc outline*(f; glyph: int): seq[Segment] =
  ## Runs the glyph's Type 2 charstring. Coordinates are in font units, y up.
  var
    stack: seq[float]
    x, y = 0.0
    hints = 0
    open, done = false
    path: seq[Segment]

  proc close() =
    if open: path.add Segment(kind: skClose)
    open = false
  proc move(dx, dy: float) =
    close()
    x += dx
    y += dy
    path.add Segment(kind: skMove, points: @[(x, y)])
    open = true
  proc line(dx, dy: float) =
    x += dx
    y += dy
    path.add Segment(kind: skLine, points: @[(x, y)])
  proc curve(dx1, dy1, dx2, dy2, dx3, dy3: float) =
    let a = (x: x + dx1, y: y + dy1)
    let b = (x: a.x + dx2, y: a.y + dy2)
    x = b.x + dx3
    y = b.y + dy3
    path.add Segment(kind: skCurve, points: @[a, b, (x, y)])

  proc run(code: Slice[int]) =
    var i = code.a
    template subroutine(subrs: Index) =
      let bias = if subrs.len < 1240: 107 elif subrs.len < 33900: 1131 else: 32768
      run(subrs[int(stack.pop) + bias])
    template s(k: int): float = stack[k]
    while i <= code.b and not done:
      let op = f.u8(i)
      inc i
      case op
      of 28:
        stack.add f.i16(i).float
        i += 2
        continue
      of 32 .. 246:
        stack.add float(op - 139)
        continue
      of 247 .. 250:
        stack.add float((op - 247) * 256 + f.u8(i) + 108)
        inc i
        continue
      of 251 .. 254:
        stack.add float(-(op - 251) * 256 - f.u8(i) - 108)
        inc i
        continue
      of 255:                             # 16.16 fixed point
        stack.add cast[int32](f.u32(i).uint32).float / 65536
        i += 4
        continue
      of 10:
        subroutine(f.localSubrs)
        continue
      of 29:
        subroutine(f.globalSubrs)
        continue
      of 11: return
      of 14: done = true
      of 1, 3, 18, 23: hints += stack.len div 2       # hstem, vstem, ...hm
      of 19, 20:                                      # hintmask, cntrmask
        hints += stack.len div 2                      # an implied vstem
        i += (hints + 7) div 8
      # The first move may have the advance width below its arguments.
      of 21: move(stack[^2], stack[^1])
      of 22: move(stack[^1], 0)
      of 4: move(0, stack[^1])
      of 5:                                           # rlineto
        for k in countup(0, stack.len - 2, 2): line(s(k), s(k + 1))
      of 6, 7:                                        # hlineto, vlineto
        for k in 0 ..< stack.len:
          if (k mod 2 == 0) == (op == 6): line(s(k), 0) else: line(0, s(k))
      of 8, 24:                                       # rrcurveto, rcurveline
        var k = 0
        while k + 6 <= stack.len:
          curve(s(k), s(k + 1), s(k + 2), s(k + 3), s(k + 4), s(k + 5))
          k += 6
        if op == 24: line(s(k), s(k + 1))
      of 25:                                          # rlinecurve
        var k = 0
        while k + 8 <= stack.len:
          line(s(k), s(k + 1))
          k += 2
        curve(s(k), s(k + 1), s(k + 2), s(k + 3), s(k + 4), s(k + 5))
      of 26, 27:                                      # vvcurveto, hhcurveto
        var k = stack.len mod 4
        var side = if k == 1: s(0) else: 0.0
        while k + 4 <= stack.len:
          if op == 26: curve(side, s(k), s(k + 1), s(k + 2), 0, s(k + 3))
          else: curve(s(k), side, s(k + 1), s(k + 2), s(k + 3), 0)
          side = 0
          k += 4
      of 30, 31:                                      # vhcurveto, hvcurveto
        var horizontal = op == 31
        var k = 0
        while k + 4 <= stack.len:
          let last = if stack.len - k == 5: s(k + 4) else: 0.0
          if horizontal: curve(s(k), 0, s(k + 1), s(k + 2), last, s(k + 3))
          else: curve(0, s(k), s(k + 1), s(k + 2), s(k + 3), last)
          horizontal = not horizontal
          k += 4
      else: raise newException(FontError, "charstring operator " & $op & " is not supported")
      stack.setLen 0

  run(f.charStrings[glyph])
  close()
  path

# ---------------------------------------------------------------- tables

proc table(f; tag: string): int =
  if tag notin f.tables: raise newException(FontError, "the font has no " & tag.strip & " table")
  f.tables[tag]

proc parseFont*(data: string): Font =
  if not data.startsWith("OTTO"):
    raise newException(FontError, "not an OpenType font with CFF outlines (.otf)")
  result.data = data
  for i in 0 ..< result.u16(4):
    let at = 12 + 16 * i
    result.tables[data[at ..< at + 4]] = result.u32(at + 8)
  result.unitsPerEm = result.u16(result.table("head") + 18)
  result.metrics = result.u16(result.table("hhea") + 34)
  let os2 = result.table("OS/2")
  if result.u16(os2) >= 2: result.capHeight = result.i16(os2 + 88)
  if result.capHeight == 0: result.capHeight = result.unitsPerEm * 7 div 10

  let cff = result.table("CFF ")
  let names = result.readIndex(cff + result.u8(cff + 2))
  let dicts = result.readIndex(names.next)
  let strings = result.readIndex(dicts.next)
  result.globalSubrs = result.readIndex(strings.next).items
  let top = result.readDict(dicts.items[0])
  if 1230 in top: raise newException(FontError, "CID-keyed fonts are not supported")
  result.charStrings = result.readIndex(cff + top[17][0]).items
  let (size, start) = (top[18][0], cff + top[18][1])
  let private = result.readDict(start ..< start + size)
  if 19 in private: result.localSubrs = result.readIndex(start + private[19][0]).items

proc glyph*(f; r: Rune): int =
  ## The glyph for a character of the Basic Multilingual Plane.
  let cmap = f.table("cmap")
  for i in 0 ..< f.u16(cmap + 2):
    let at = cmap + f.u32(cmap + 4 + 8 * i + 4)
    if f.u16(at) != 4: continue           # format 4: segments of code points
    let doubled = f.u16(at + 6)
    for seg in countup(0, doubled - 2, 2):
      let (ends, starts) = (at + 14 + seg, at + 16 + doubled + seg)
      if r.int > f.u16(ends): continue
      if r.int < f.u16(starts): break
      let (delta, rangeAt) = (f.u16(starts + doubled), starts + 2 * doubled)
      if f.u16(rangeAt) == 0: return (r.int + delta) and 0xffff
      let g = f.u16(rangeAt + f.u16(rangeAt) + 2 * (r.int - f.u16(starts)))
      return if g == 0: 0 else: (g + delta) and 0xffff

proc advance*(f; glyph: int): int =
  f.u16(f.table("hmtx") + 4 * min(glyph, f.metrics - 1))

# ---------------------------------------------------------------- kerning

proc coverageIndex(f; at, glyph: int): int =
  ## Position of the glyph in a coverage table, or -1.
  for i in 0 ..< f.u16(at + 2):
    if f.u16(at) == 1:
      if f.u16(at + 4 + 2 * i) == glyph: return i
    else:
      let r = at + 4 + 6 * i
      if glyph in f.u16(r) .. f.u16(r + 2): return f.u16(r + 4) + glyph - f.u16(r)
  -1

proc glyphClass(f; at, glyph: int): int =
  if f.u16(at) == 1:
    let i = glyph - f.u16(at + 2)
    if i in 0 ..< f.u16(at + 4): return f.u16(at + 6 + 2 * i)
  else:
    for i in 0 ..< f.u16(at + 2):
      let r = at + 4 + 6 * i
      if glyph in f.u16(r) .. f.u16(r + 2): return f.u16(r + 4)

proc valueSize(format: int): int =
  for bit in 0 .. 7: result += 2 * (format shr bit and 1)

proc pairAdvance(f; at, left, right: int): tuple[found: bool; units: int] =
  ## One pair adjustment subtable. XAdvance is the third possible field.
  let i = f.coverageIndex(at + f.u16(at + 2), left)
  if i < 0: return
  let (format1, format2) = (f.u16(at + 4), f.u16(at + 6))
  let (size1, size) = (valueSize(format1), valueSize(format1) + valueSize(format2))
  proc xAdvance(value: int): int =
    if (format1 and 4) == 0: 0 else: f.i16(value + valueSize(format1 and 3))
  if f.u16(at) == 1:                      # pairs of glyphs
    let pairs = at + f.u16(at + 10 + 2 * i)
    for k in 0 ..< f.u16(pairs):
      let rec = pairs + 2 + k * (2 + size)
      if f.u16(rec) == right: return (true, xAdvance(rec + 2))
  else:                                   # pairs of glyph classes
    let c1 = f.glyphClass(at + f.u16(at + 8), left)
    let c2 = f.glyphClass(at + f.u16(at + 10), right)
    if size1 > 0: result.units = xAdvance(at + 16 + (c1 * f.u16(at + 14) + c2) * size)
    result.found = true

proc kerning*(f; left, right: int): int =
  ## From the GPOS table's "kern" feature. A plain Latin word needs nothing
  ## more than this from a text shaper.
  if "GPOS" notin f.tables: return
  let gpos = f.table("GPOS")
  let (features, lookups) = (gpos + f.u16(gpos + 6), gpos + f.u16(gpos + 8))
  var wanted: set[uint16]
  for i in 0 ..< f.u16(features):
    let rec = features + 2 + 6 * i
    if f.data[rec ..< rec + 4] != "kern": continue
    let feature = features + f.u16(rec + 4)
    for k in 0 ..< f.u16(feature + 2): wanted.incl f.u16(feature + 4 + 2 * k).uint16
  for i in wanted:
    let lookup = lookups + f.u16(lookups + 2 + 2 * i.int)
    for k in 0 ..< f.u16(lookup + 4):     # the first subtable that applies wins
      var (kind, at) = (f.u16(lookup), lookup + f.u16(lookup + 6 + 2 * k))
      if kind == 9: (kind, at) = (f.u16(at + 2), at + f.u32(at + 4))   # a 32-bit pointer
      if kind != 2: continue
      let (found, units) = f.pairAdvance(at, left, right)
      if found:
        result += units
        break
