## RGBA images: a high-quality downscale and a PNG encoder, with its own
## DEFLATE compressor (RFC 1951) so the tools need nothing but Nim.

import std/[algorithm, bitops, heapqueue, math]

type
  Rgba* = array[4, uint8]           ## straight (not premultiplied) alpha
  Image* = object
    size*: int                      ## images here are square
    data*: seq[Rgba]                ## rows, top to bottom

proc initImage*(size: int): Image = Image(size: size, data: newSeq[Rgba](size * size))

proc toByte*(v: float): uint8 = uint8(clamp(round(v), 0, 255))

proc resized*(img: Image; size: int): Image =
  ## Lanczos-3, one axis at a time, on premultiplied colors so transparent
  ## pixels don't bleed into the edges.
  type Px = array[4, float]
  let scale = img.size / size
  var weights = newSeq[tuple[first: int; w: seq[float]]](size)
  for i in 0 ..< size:
    let center = (i.float + 0.5) * scale
    let (a, b) = (max(0, int(center - 3 * scale)), min(img.size, int(ceil(center + 3 * scale))))
    var w = newSeq[float](b - a)
    for j in a ..< b:
      let x = (j.float + 0.5 - center) / scale
      w[j - a] = if abs(x) < 1e-9: 1.0
                 elif abs(x) >= 3: 0.0
                 else: 3 * sin(PI * x) * sin(PI * x / 3) / (PI * PI * x * x)
    let total = sum(w)
    for v in w.mitems: v /= total
    weights[i] = (a, w)

  var rows = newSeq[Px](size * img.size)         # scaled horizontally only
  for y in 0 ..< img.size:
    for x in 0 ..< size:
      let (first, w) = weights[x]
      for j, k in w:
        let p = img.data[y * img.size + first + j]
        for c in 0 .. 2: rows[y * size + x][c] += k * p[c].float * p[3].float / 255
        rows[y * size + x][3] += k * p[3].float
  result = initImage(size)
  for y in 0 ..< size:
    let (first, w) = weights[y]
    for x in 0 ..< size:
      var sum: Px
      for j, k in w:
        for c in 0 .. 3: sum[c] += k * rows[(first + j) * size + x][c]
      if sum[3] >= 0.5:
        for c in 0 .. 2: result.data[y * size + x][c] = toByte(sum[c] * 255 / sum[3])
        result.data[y * size + x][3] = toByte(sum[3])

# ---------------------------------------------------------------- DEFLATE

type
  BitWriter = object
    bytes: string
    acc: uint64
    count: int
  Code = tuple[bits: uint32; len: int]
  Token = object       # a literal byte when dist is 0, else a match
    value, dist: int

const
  window = 32768
  minMatch = 3
  maxMatch = 258
  blockTokens = 16384
  codeOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

proc put(w: var BitWriter; value: uint32; len: int) =
  ## Least significant bit first.
  w.acc = w.acc or (value.uint64 shl w.count)
  w.count += len
  while w.count >= 8:
    w.bytes.add char(w.acc and 0xff)
    w.acc = w.acc shr 8
    w.count -= 8

proc put(w: var BitWriter; c: Code) = w.put(c.bits, c.len)

func bucket(v, direct, perBit: int): tuple[symbol, extraBits, extra: int] =
  ## DEFLATE's length and distance codes: the first `direct` values have a code
  ## each, after that there are `perBit` codes for every extra bit.
  if v < direct: return (v, 0, 0)
  let bits = fastLog2(v) - fastLog2(perBit)
  (direct + (bits - 1) * perBit + (v shr bits) - perBit, bits, v and ((1 shl bits) - 1))

func lengthCode(len: int): tuple[symbol, extraBits, extra: int] =
  if len == maxMatch: return (285, 0, 0)
  result = bucket(len - minMatch, 8, 4)
  result.symbol += 257

func distCode(dist: int): tuple[symbol, extraBits, extra: int] = bucket(dist - 1, 4, 2)

proc codeLengths(freqs: seq[int]; limit: int): seq[int] =
  ## Huffman code lengths of at most `limit` bits.
  var freqs = freqs
  while true:
    result = newSeq[int](freqs.len)
    var queue: HeapQueue[tuple[freq, node: int]]
    var parent = newSeq[int](freqs.len)
    for i, f in freqs:
      if f > 0: queue.push (f, i)
    if queue.len == 1:
      result[queue[0].node] = 1
      return
    while queue.len > 1:
      let (a, b) = (queue.pop, queue.pop)
      parent[a.node] = parent.len
      parent[b.node] = parent.len
      queue.push (a.freq + b.freq, parent.len)
      parent.add 0                        # 0 marks the root: never a parent itself
    for i, f in freqs:
      if f > 0:
        var node = i
        while parent[node] != 0:
          node = parent[node]
          inc result[i]
    if max(result) <= limit: return
    for f in freqs.mitems:                # flatten the tree and try again
      if f > 0: f = f div 2 + 1

proc codes(lengths: seq[int]): seq[Code] =
  ## Canonical codes, bit-reversed as DEFLATE wants them.
  result = newSeq[Code](lengths.len)
  var next = 0'u32
  for len in 1 .. 15:
    for i, l in lengths:
      if l == len:
        var rev = 0'u32
        for b in 0 ..< len:
          if (next shr b and 1) == 1: rev = rev or 1'u32 shl (len - 1 - b)
        result[i] = (rev, len)
        inc next
    next = next shl 1

proc tokenize(data: string): seq[Token] =
  ## LZ77 with hash chains, looking one byte ahead for a longer match.
  var
    head = newSeq[int](1 shl 15)
    prev = newSeq[int](data.len)
  head.fill(-1)
  proc hash(i: int): int =
    ((data[i].ord shl 10) xor (data[i + 1].ord shl 5) xor data[i + 2].ord) and 0x7fff
  proc insert(i: int) =
    if i + minMatch <= data.len:
      prev[i] = head[hash(i)]
      head[hash(i)] = i
  proc longest(i: int): Token =
    if i + minMatch > data.len: return
    var j = head[hash(i)]
    let limit = min(maxMatch, data.len - i)
    for _ in 0 ..< 512:
      if j < 0 or i - j > window: break
      if result.value < limit and data[j + result.value] == data[i + result.value]:
        var n = 0
        while n < limit and data[j + n] == data[i + n]: inc n
        if n > result.value: result = Token(value: n, dist: i - j)
        if n == limit: break
      j = prev[j]
    if result.value < minMatch: result = Token()

  var i = 0
  var match = if data.len > 0: longest(0) else: Token()
  while i < data.len:
    insert i
    let next = if i + 1 < data.len: longest(i + 1) else: Token()
    if match.dist > 0 and match.value >= next.value:
      result.add match
      for k in i + 1 ..< i + match.value: insert k
      i += match.value
      match = if i < data.len: longest(i) else: Token()
    else:
      result.add Token(value: data[i].ord)
      inc i
      match = next

proc writeBlock(w: var BitWriter; tokens: openArray[Token]; last: bool) =
  var litFreq = newSeq[int](286)
  var distFreq = newSeq[int](30)
  litFreq[256] = 1                        # end of block
  for t in tokens:
    if t.dist == 0: inc litFreq[t.value]
    else:
      inc litFreq[lengthCode(t.value).symbol]
      inc distFreq[distCode(t.dist).symbol]
  if max(distFreq) == 0: distFreq[0] = 1  # at least one code is required

  var litLens = codeLengths(litFreq, 15)
  var distLens = codeLengths(distFreq, 15)
  while litLens.len > 257 and litLens[^1] == 0: litLens.setLen(litLens.len - 1)
  while distLens.len > 1 and distLens[^1] == 0: distLens.setLen(distLens.len - 1)

  # The code lengths themselves, run-length encoded and Huffman coded.
  let all = litLens & distLens
  var runs: seq[tuple[symbol, extraBits, extra: int]]
  var i = 0
  while i < all.len:
    var n = 1
    while i + n < all.len and all[i + n] == all[i]: inc n
    i += n
    let v = all[i - 1]
    if v == 0:
      while n >= 3:
        let k = min(n, 138)
        runs.add(if k <= 10: (17, 3, k - 3) else: (18, 7, k - 11))
        n -= k
    else:
      runs.add (v, 0, 0)
      dec n
      while n >= 3:
        let k = min(n, 6)
        runs.add (16, 2, k - 3)
        n -= k
    for _ in 0 ..< n: runs.add (v, 0, 0)
  var runFreq = newSeq[int](19)
  for r in runs: inc runFreq[r.symbol]
  let runLens = codeLengths(runFreq, 7)
  var orderLen = 19
  while orderLen > 4 and runLens[codeOrder[orderLen - 1]] == 0: dec orderLen

  w.put(uint32(last), 1)
  w.put(2, 2)                             # dynamic Huffman codes
  w.put(uint32(litLens.len - 257), 5)
  w.put(uint32(distLens.len - 1), 5)
  w.put(uint32(orderLen - 4), 4)
  for s in codeOrder[0 ..< orderLen]: w.put(uint32(runLens[s]), 3)
  let (runCodes, litCodes, distCodes) = (codes(runLens), codes(litLens), codes(distLens))
  for r in runs:
    w.put runCodes[r.symbol]
    w.put(uint32(r.extra), r.extraBits)
  for t in tokens:
    if t.dist == 0: w.put litCodes[t.value]
    else:
      let (l, d) = (lengthCode(t.value), distCode(t.dist))
      w.put litCodes[l.symbol]
      w.put(uint32(l.extra), l.extraBits)
      w.put distCodes[d.symbol]
      w.put(uint32(d.extra), d.extraBits)
  w.put litCodes[256]

proc be32*(v: int): string =
  ## Big-endian, as PNG and ICNS store numbers.
  for shift in [24, 16, 8, 0]: result.add char(v shr shift and 0xff)

proc zlib(data: string): string =
  var w = BitWriter(bytes: "\x78\xda")
  let tokens = tokenize(data)
  var i = 0
  while true:
    let next = min(i + blockTokens, tokens.len)
    w.writeBlock(tokens.toOpenArray(i, next - 1), last = next == tokens.len)
    i = next
    if i == tokens.len: break
  if w.count > 0: w.put(0, 8 - w.count)
  var (a, b) = (1, 0)                     # Adler-32
  for c in data:
    a = (a + c.ord) mod 65521
    b = (b + a) mod 65521
  w.bytes & be32(b shl 16 or a)

# ---------------------------------------------------------------- PNG

const crcTable = block:
  var t: array[256, uint32]
  for i in 0 .. 255:
    var c = uint32(i)
    for _ in 0 .. 7: c = if (c and 1) == 1: 0xedb88320'u32 xor (c shr 1) else: c shr 1
    t[i] = c
  t

proc crc32(s: string): int =
  var c = 0xffffffff'u32
  for ch in s: c = crcTable[(c xor uint32(ch)) and 0xff] xor (c shr 8)
  int(not c)

proc paeth(a, b, c: int): int =
  let (pa, pb, pc) = (abs(b - c), abs(a - c), abs(a + b - 2 * c))
  if pa <= pb and pa <= pc: a elif pb <= pc: b else: c

proc encodePng*(img: Image): string =
  proc chunk(kind, data: string): string = be32(data.len) & kind & data & be32(crc32(kind & data))
  let stride = img.size * 4
  proc at(x, y: int): int =               # byte x of row y; 0 outside the image
    if x < 0 or y < 0: 0 else: img.data[y * img.size + x div 4][x mod 4].int
  var raw = newStringOfCap((stride + 1) * img.size)
  for y in 0 ..< img.size:
    # Each row gets the filter that leaves the smallest differences.
    var best: string
    var bestCost = int.high
    for filter in 0 .. 4:
      var row = newString(stride)
      var cost = 0
      for x in 0 ..< stride:
        let (left, up, corner) = (at(x - 4, y), at(x, y - 1), at(x - 4, y - 1))
        let predicted = case filter
                        of 0: 0
                        of 1: left
                        of 2: up
                        of 3: (left + up) div 2
                        else: paeth(left, up, corner)
        let d = (at(x, y) - predicted) and 0xff
        row[x] = char(d)
        cost += min(d, 256 - d)
      if cost < bestCost: (best, bestCost) = (char(filter) & row, cost)
    raw.add best
  "\x89PNG\r\n\x1a\n" &
    chunk("IHDR", be32(img.size) & be32(img.size) & "\x08\x06\x00\x00\x00") &   # 8-bit RGBA
    chunk("IDAT", zlib(raw)) & chunk("IEND", "")
