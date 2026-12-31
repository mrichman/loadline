## What `loadline --tui` draws: one frame of text for a given terminal size.
##
## Pure code (tui.nim does the terminal I/O), so the layout is unit tested.
## Colors are 256-color ANSI codes, which macOS Terminal, Windows Terminal and
## the common Linux terminals all show; `color = false` (NO_COLOR) leaves them
## out. Number formats are the tray's, which match the window's.

when defined(nimony):
  {.feature: "v2".}
  import compat

import std/[algorithm, math, options, sequtils, unicode]
import std/strutils except align, alignLeft   # these count bytes, not characters
import sysinfo, traytext

type
  TuiState* = object
    appName*, version*: string
    info*: SystemInfo
    snap*: Snapshot
    ready*: bool                    ## false until the first sample with rates
    cpuHist*, rxHist*, txHist*: seq[float]
    intervalMs*: int
    paused*, fahrenheit*, sortByMem*: bool

  Style = enum
    sNone, sDim, sBold, sTitle, sUser, sSystem, sEff, sPerf, sMem, sGpu, sNet,
    sOk, sWarn, sCrit

  Seg = tuple[text: string; style: Style]

  Line = object
    segs: seq[Seg]
    prio: int     ## 0 always shown; 1, then 2, are dropped first when short of rows

const
  historyLen = 300
  minWidth* = 50
  minHeight* = 12
  styleCodes: array[Style, string] = [
    "", "\e[38;5;244m", "\e[1m", "\e[1;38;5;141m", "\e[38;5;141m", "\e[38;5;205m",
    "\e[38;5;43m", "\e[38;5;141m", "\e[38;5;177m", "\e[38;5;79m", "\e[38;5;75m",
    "\e[38;5;114m", "\e[38;5;214m", "\e[38;5;203m"]
  eighths = ["", "▏", "▎", "▍", "▌", "▋", "▊", "▉"]
  sparks = ["▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"]

# ------------------------------------------------------------------ building blocks

proc add(l: var Line; text: string; style = sNone) = l.segs.add (text, style)

proc width(l: Line): int =
  result = 0
  for s in l.segs: result += s.text.runeLen

proc line(prio = 0): Line = Line(prio: prio)

proc render(l: Line; width: int; color: bool): string =
  ## Cuts the line at `width` columns (every character used here is one column wide).
  result = ""
  var left = width
  for s in l.segs:
    if left <= 0: break
    let n = s.text.runeLen
    let text = if n <= left: s.text else: s.text.runeSubStr(0, left)
    left -= min(n, left)
    if color and s.style != sNone: result.add styleCodes[s.style] & text & "\e[0m"
    else: result.add text

proc level(pct: float; normal: Style): Style =
  if pct >= 90: sCrit elif pct >= 75: sWarn else: normal

proc addBar(l: var Line; pct: float; width: int; style: Style) =
  ## A bar with 1/8-cell resolution.
  let eighthsFilled = int(round(clamp(pct, 0, 100) / 100 * float(width * 8)))
  let full = eighthsFilled div 8
  var filled = "█".repeat(full)
  var used = full
  if eighthsFilled mod 8 > 0 and full < width:
    filled.add eighths[eighthsFilled mod 8]
    inc used
  l.add filled, level(pct, style)
  l.add "░".repeat(width - used), sDim

proc spark(v, maxV: float): string =
  if maxV <= 0: sparks[0]
  else: sparks[clamp(int(v / maxV * 7.999), 0, 7)]

proc addSpark(l: var Line; values: seq[float]; width: int; maxV: float; style: Style) =
  let start = max(0, values.len - width)
  l.add " ".repeat(width - (values.len - start))
  var s = ""
  for v in values[start .. ^1]: s.add spark(v, maxV)
  l.add s, style

proc pct(v: float): string = align(fmtPct(v), 4)

proc fmtUptime*(secs: float): string =
  let s = int(secs)
  let (d, h, m) = (s div 86400, s mod 86400 div 3600, s mod 3600 div 60)
  if d > 0: $d & "d " & $h & "h " & $m & "m"
  elif h > 0: $h & "h " & $m & "m"
  else: $m & "m " & $(s mod 60) & "s"

proc pushHistory*(st: var TuiState) =
  ## Records the current snapshot in the charts' history.
  template push(h: var seq[float]; v: float) =
    h.add v
    if h.len > historyLen: h.delete(0)
  push(st.cpuHist, st.snap.cpu.total)
  push(st.rxHist, st.snap.net.rxRate)
  push(st.txHist, st.snap.net.txRate)

# ------------------------------------------------------------------ sections

proc header(st: TuiState; width: int): Line =
  var right = line()
  if st.paused: right.add "‖ Paused", sWarn
  else:
    right.add "● ", sOk
    right.add "Live " & (if st.intervalMs < 1000: $(st.intervalMs.float / 1000) & "s"
                        else: $(st.intervalMs div 1000) & "s"), sDim
  var left = line()
  left.add st.appName, sTitle
  var facts = " " & st.version & " · " & st.info.hostname & " · " & st.info.os
  if st.ready: facts.add " · up " & fmtUptime(st.snap.uptime)
  left.add facts, sDim
  let room = width - right.width - 1
  result = line()
  if left.width > room:
    result.add render(left, room, false)   # plain: cut mid-segment without broken codes
  else:
    result.segs = left.segs
    result.add " ".repeat(room - left.width)
  result.add " "
  for s in right.segs: result.segs.add s

proc cpuLines(st: TuiState; barW: int): seq[Line] =
  result = @[]
  let c = st.snap.cpu
  var l = line()
  l.add "CPU  ", sBold
  l.add pct(c.total) & " ", level(c.total, sNone)
  l.addBar(c.total, barW, sUser)
  l.add "  user ", sDim
  l.add formatFloat(c.user, ffDecimal, 1) & "%", sUser
  l.add "  system ", sDim
  l.add formatFloat(c.system, ffDecimal, 1) & "%", sSystem
  result.add l

  var facts: seq[string] = @[]
  if c.freqAvg.isSome: facts.add fmtFreq(c.freqAvg.get)
  if c.temp.isSome: facts.add fmtTemp(c.temp.get, st.fahrenheit)
  if st.snap.load.len == 3:
    facts.add "load " & st.snap.load.mapIt(formatFloat(it, ffDecimal, 2)).join(" ")
  if facts.len > 0:
    var d = line(1)
    d.add "          " & facts.join(" · "), sDim
    result.add d

  # One cell per core, grouped by kind, then the group's load and clock.
  var g = line(1)
  g.add "          "
  for i, grp in c.groups:
    if i > 0: g.add "   "
    let style = if grp.kind == "E": sEff elif grp.kind == "P": sPerf else: sUser
    if grp.kind.len > 0: g.add grp.kind & " ", style
    var cells = ""
    for core in grp.cores:
      if core < c.cores.len: cells.add spark(c.cores[core], 100)
    g.add cells, style
    g.add " " & fmtPct(grp.load), sDim
    if grp.freq.isSome: g.add " " & fmtFreq(grp.freq.get), sDim
  result.add g

  var h = line(2)
  h.add "          "
  h.addSpark(st.cpuHist, barW, 100, sUser)
  h.add "  history", sDim
  result.add h

proc memLine(st: TuiState; barW: int): Line =
  let m = st.snap.mem
  let p = if m.total == 0: 0.0 else: m.used.float / m.total.float * 100
  result = line()
  result.add "MEM  ", sBold
  result.add pct(p) & " ", level(p, sNone)
  result.addBar(p, barW, sMem)
  result.add "  " & fmtBytes(m.used.float) & " of " & fmtBytes(m.total.float), sDim
  if m.swapTotal > 0:
    result.add " · swap " & fmtBytes(m.swapUsed.float) & " of " & fmtBytes(m.swapTotal.float), sDim

proc gpuLines(st: TuiState; barW: int): seq[Line] =
  result = @[]
  for i, g in st.snap.gpus:
    var l = line(if i == 0: 0 else: 1)
    l.add((if i == 0: "GPU  " else: "     "), sBold)
    if g.util.isSome:
      l.add pct(g.util.get) & " ", level(g.util.get, sNone)
      l.addBar(g.util.get, barW, sGpu)
    else:
      l.add "   — ", sDim
      l.add " ".repeat(barW)
    var facts = @[g.name]
    if g.temp.isSome: facts.add fmtTemp(g.temp.get, st.fahrenheit)
    if g.memUsed.isSome:
      facts.add fmtBytes(g.memUsed.get.float) &
                (if g.memTotal.isSome: " of " & fmtBytes(g.memTotal.get.float) else: "")
    l.add "  " & facts.join(" · "), sDim
    result.add l

proc netLines(st: TuiState; barW: int): seq[Line] =
  result = @[]
  var l = line()
  l.add "NET  ", sBold
  l.add "↓ ", sNet
  l.add alignLeft(fmtRate(st.snap.net.rxRate), 12)
  l.add "↑ ", sSystem
  l.add fmtRate(st.snap.net.txRate)
  result.add l
  var peak = 1.0
  for v in st.rxHist: peak = max(peak, v)
  for v in st.txHist: peak = max(peak, v)
  let half = max(4, (barW - 2) div 2)
  var h = line(2)
  h.add "          "
  h.addSpark(st.rxHist, half, peak, sNet)
  h.add "  "
  h.addSpark(st.txHist, half, peak, sSystem)
  h.add "  history", sDim
  result.add h

proc diskLines(st: TuiState; barW: int): seq[Line] =
  result = @[]
  for i, d in st.snap.disks:
    if i >= 4: break
    let p = if d.total == 0: 0.0 else: d.used.float / d.total.float * 100
    var l = line(if i == 0: 0 else: 1)
    l.add((if i == 0: "DISK " else: "     "), sBold)
    l.add pct(p) & " ", level(p, sNone)
    l.addBar(p, barW, sNet)
    l.add "  " & d.mount & " · " & fmtBytes(d.used.float) & " of " & fmtBytes(d.total.float), sDim
    result.add l

proc mostMemoryFirst(a, b: ProcSnapshot): int = cmp(b.mem, a.mem)

proc procLines(st: TuiState; width, rows: int): seq[Line] =
  let nameW = max(8, width - 7 - 2 - 7 - 2 - 9 - 1)
  var hdr = line()
  hdr.add align("PID", 7) & "  " & alignLeft("NAME", nameW), sDim
  hdr.add align("CPU %", 7), (if st.sortByMem: sDim else: sBold)
  hdr.add "  " & align("MEMORY", 9), (if st.sortByMem: sBold else: sDim)
  result = @[hdr]
  var procs = st.snap.procs
  if st.sortByMem: procs.sort(mostMemoryFirst)
  for p in procs[0 ..< min(procs.len, rows - 1)]:
    var l = line()
    l.add align($p.pid, 7), sDim
    let name = if p.name.runeLen > nameW: p.name.runeSubStr(0, nameW - 1) & "…" else: p.name
    l.add "  " & alignLeft(name, nameW)
    l.add align(formatFloat(p.cpu, ffDecimal, 1), 7), level(p.cpu, sNone)
    l.add "  " & align(fmtBytes(p.mem.float), 9), sDim
    result.add l

proc footer(st: TuiState): Line =
  result = line()
  for (key, what) in [("q", "quit"), ("space", if st.paused: "resume" else: "pause"),
                      ("+/-", "interval"),
                      ("s", "sort by " & (if st.sortByMem: "CPU" else: "memory")),
                      ("t", if st.fahrenheit: "°C" else: "°F")]:
    result.add " " & key, sBold
    result.add " " & what & " ", sDim

# ------------------------------------------------------------------ frame

proc frame*(st: TuiState; width, height: int; color = true): seq[string] =
  ## At most `height` lines, none wider than `width` columns.
  if width < minWidth or height < minHeight:
    let msg = "Terminal too small: " & $width & "×" & $height & ", need " &
              $minWidth & "×" & $minHeight
    return @[msg.runeSubStr(0, width)]
  var top = @[st.header(width), line(2)]
  if not st.ready:
    var l = line()
    l.add "Sampling…", sDim
    top.add l
    return top.mapIt(it.render(width, color))

  let barW = clamp((width - 12) div 3, 10, 40)
  top.add st.cpuLines(barW)
  top.add st.memLine(barW)
  top.add st.gpuLines(barW)
  top.add st.netLines(barW)
  top.add st.diskLines(barW)
  top.add line(2)

  # Drop the least important lines until at least three processes fit.
  let reserved = 1 + 1 + 3   # process header, footer, three rows
  for prio in [2, 1]:
    var i = top.high
    while top.len + reserved > height and i >= 0:
      if top[i].prio == prio: top.delete(i)
      dec i
  if top.len + reserved > height: top.setLen(max(1, height - reserved))

  let procRows = height - top.len - 1
  var lines = top & st.procLines(width, procRows)
  lines.add st.footer
  lines.mapIt(it.render(width, color))
