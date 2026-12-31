## Contents of the CPU, RAM, disk and network panels that open from the macOS menu bar,
## built from a snapshot. Kept apart from the drawing (native/panel_macos.nim) so they
## can be unit tested.

when defined(nimony):
  {.feature: "v2".}

import std/[algorithm, math, options, sequtils, strutils]
import sysinfo, traytext, netinfo
when defined(nimony): import compat

const
  panelProcs* = 8         ## processes listed
  panelDiskProcs* = 5     ## in the disk panel, where few are ever active
  panelHistory* = 120     ## samples in the usage chart

type
  PanelKind* = enum
    pkCpu, pkRam, pkDisk, pkNet

  PanelColor* = enum
    pcNone, pcRed, pcBlue, pcGray, pcTeal, pcIndigo, pcOrange, pcPink, pcGreen

  PanelRow* = object
    label*, value*: string  ## a value may have several lines
    value2*: string         ## second column, processes only
    symbol*: string         ## facts: SF Symbol name; speeds: the unit
    color*: PanelColor
    pid*: int               ## processes only, to look up the icon

  PanelPart* = object
    percent*: float
    color*: PanelColor

  PanelSection* = object
    title*: string
    rows*: seq[PanelRow]

  PanelRates* = object
    ## A chart of two rates back to back around a middle line, each scaled to
    ## its own peak, which is printed beside it.
    up*, down*: seq[float]          ## % of the peak, oldest first
    upPeak*, downPeak*: string

  Panel* = object
    title*, total*: string
    parts*: seq[PanelPart]  ## the ring, clockwise from the top
    bar*: bool              ## the parts also as a bar, below the first detail
    history*: seq[float]    ## load in %, oldest first
    rates*: PanelRates      ## drawn instead of `history` when not empty
    cores*: seq[PanelPart]
    grid*: seq[PanelPart]   ## connectivity checks, oldest first; colors only
    speeds*: seq[PanelRow]  ## upload and download, in place of the ring
    facts*: seq[PanelRow]   ## beside the ring
    details*, loads*, procs*: seq[PanelRow]
    sections*: seq[PanelSection]   ## below the details

proc plural(n: int; unit: string): string = $n & " " & unit & (if n == 1: "" else: "s")

proc fmtUptimeLong*(seconds: float): string =
  ## The two largest units: "6 days, 6 hours", "3 hours, 1 minute".
  let m = int(seconds) div 60
  if m >= 24 * 60: plural(m div (24 * 60), "day") & ", " & plural(m div 60 mod 24, "hour")
  elif m >= 60: plural(m div 60, "hour") & ", " & plural(m mod 60, "minute")
  else: plural(m, "minute")

proc groupColor(g: CoreGroup): PanelColor =
  case g.kind
  of "E": pcTeal
  of "P": pcIndigo
  else: pcBlue

proc cpuPanel*(s: Snapshot; history: openArray[float]; fahrenheit: bool): Panel =
  template mhz(v: float): string = formatFloat(v, ffDecimal, 0).strip(leading = false, chars = {'.'}) & " MHz"
  result = Panel(title: "CPU", total: fmtPct(s.cpu.total), history: @history,
                 parts: @[PanelPart(percent: s.cpu.system, color: pcRed),
                          PanelPart(percent: s.cpu.user, color: pcBlue)])
  if s.cpu.temp.isSome:
    result.facts.add PanelRow(label: "Temperature", value: fmtTemp(s.cpu.temp.get, fahrenheit),
                              symbol: "thermometer")
  if s.cpu.freqAvg.isSome:
    result.facts.add PanelRow(label: "Frequency", value: fmtFreq(s.cpu.freqAvg.get),
                              symbol: "waveform.path.ecg")
  result.facts.add PanelRow(label: "Uptime", value: fmtUptimeLong(s.uptime), symbol: "clock")

  result.details = @[
    PanelRow(label: "System:", value: fmtPct(s.cpu.system), color: pcRed),
    PanelRow(label: "User:", value: fmtPct(s.cpu.user), color: pcBlue),
    PanelRow(label: "Idle:", value: fmtPct(s.cpu.idle), color: pcGray)]
  var freqs: seq[PanelRow] = @[]
  if s.cpu.freqAvg.isSome:
    freqs.add PanelRow(label: "All cores:", value: mhz(s.cpu.freqAvg.get))
  for g in s.cpu.groups:
    for i in g.cores: result.cores.add PanelPart(percent: s.cpu.cores[i], color: groupColor(g))
    if g.kind == "": continue   # all cores alike: the totals already say it
    let label = g.name & " cores:"
    result.details.add PanelRow(label: label, value: fmtPct(g.load), color: groupColor(g))
    if g.freq.isSome:
      freqs.add PanelRow(label: label, value: mhz(g.freq.get), color: groupColor(g))

  if freqs.len > 0: result.sections.add PanelSection(title: "Frequency", rows: freqs)

  if s.load.len == 3:
    for i, label in ["1 minute", "5 minutes", "15 minutes"]:
      result.loads.add PanelRow(label: label, value: formatFloat(s.load[i], ffDecimal, 2))
  for p in s.procs[0 ..< min(panelProcs, s.procs.len)]:   # busiest first
    result.procs.add PanelRow(label: p.name, value: formatFloat(p.cpu, ffDecimal, 1) & "%",
                              pid: p.pid)

# ---------------------------------------------------------------- RAM

proc fmtMem*(bytes: uint64): string =
  ## "1.08 TB", "36.18 GB", "965 MB", "0 KB": two decimals from gigabytes up.
  let n = bytes.float
  if n >= 1024.0 * 1024 * 1024 * 1024: formatFloat(n / (1024.0 * 1024 * 1024 * 1024), ffDecimal, 2) & " TB"
  elif n >= 1024.0 * 1024 * 1024: formatFloat(n / (1024.0 * 1024 * 1024), ffDecimal, 2) & " GB"
  elif n >= 1024.0 * 1024: $int(n / (1024.0 * 1024) + 0.5) & " MB"
  else: $int(n / 1024 + 0.5) & " KB"

proc panelMem(p: ProcSnapshot): uint64 = (if p.footprint > 0: p.footprint else: p.mem)

proc largerFirst(a, b: (uint64, int)): int =
  result = cmp(b[0], a[0])
  if result == 0: result = cmp(b[1], a[1])

proc topByMemory*(procs: openArray[ProcSnapshot]; n = panelProcs): seq[ProcSnapshot] =
  result = @[]
  var order = newSeq[(uint64, int)](procs.len)
  for i, p in procs: order[i] = (panelMem(p), i)
  order.sort(largerFirst)
  for i in 0 ..< min(n, order.len): result.add procs[order[i][1]]

proc ramPanel*(s: Snapshot; history: openArray[float]; top: openArray[ProcSnapshot]): Panel =
  ## `top`: the processes to list, from `topByMemory`.
  let m = s.mem
  proc share(bytes: uint64): float = (if m.total == 0: 0.0 else: bytes.float / m.total.float * 100)
  result = Panel(title: "RAM", total: fmtPct(share(m.used)), history: @history, bar: true)
  result.facts.add PanelRow(label: "Usage", value: fmtMem(m.used), symbol: "memorychip")
  result.details.add PanelRow(label: "Used:", value: fmtMem(m.used))
  if m.split.isSome:
    let x = m.split.get
    result.facts.add PanelRow(label: "Memory pressure", value: fmtPct(x.pressure),
                              symbol: "waveform.path.ecg")
    for (label, bytes, color) in [("App:", x.app, pcBlue), ("Wired:", x.wired, pcOrange),
                                  ("Compressed:", x.compressed, pcPink)]:
      result.parts.add PanelPart(percent: share(bytes), color: color)
      result.details.add PanelRow(label: label, value: fmtMem(bytes), color: color)
  else:
    result.parts.add PanelPart(percent: share(m.used), color: pcBlue)
  result.facts.add PanelRow(label: "Swap", value: fmtMem(m.swapUsed), symbol: "arrow.triangle.swap")
  result.details.add PanelRow(label: "Free:", value: fmtMem(m.total - min(m.used, m.total)), color: pcGray)
  if m.split.isSome:
    result.details.add PanelRow(label: "Memory pressure:", value: m.split.get.level)
  for p in top:
    result.procs.add PanelRow(label: p.name, value: fmtMem(panelMem(p)), pid: p.pid)

# ---------------------------------------------------------------- disk

proc fmtDisk*(bytes: float; digits: range[1..2]): string =
  ## Decimal units, as drives are sold and Finder shows them: "973.1 GB".
  const units = ["KB", "MB", "GB", "TB", "PB"]
  var (v, i) = (bytes / 1000, 0)
  # Compare as printed, so 999.96 GB becomes "1.0 TB" and not "1000.0 GB".
  while round(v, if i == 0: 0 else: digits) >= 1000 and i < units.high:
    v /= 1000
    inc i
  if i == 0: $int(round(v)) & " KB" else: formatFloat(v, ffDecimal, digits) & " " & units[i]

proc fmtDiskRate*(bytesPerSec: float): string =
  ## "173 KB/s", "7.1 MB/s", "293 MB/s", "1.2 GB/s"
  if bytesPerSec >= 99.95e6 and bytesPerSec < 999.5e6: $int(round(bytesPerSec / 1e6)) & " MB/s"
  elif bytesPerSec >= 999.5e6: fmtDisk(max(bytesPerSec, 1e9), 1) & "/s"
  else: fmtDisk(bytesPerSec, 1) & "/s"

proc ioRate(p: ProcSnapshot): float = p.diskRead.get(0) + p.diskWrite.get(0)

proc busierDisk(a, b: ProcSnapshot): int = cmp(ioRate(b), ioRate(a))

proc topByDisk*(procs: openArray[ProcSnapshot]; n = panelDiskProcs): seq[ProcSnapshot] =
  ## Only processes that read or wrote something.
  result = procs.filterIt(ioRate(it) > 0)
  result.sort(busierDisk)
  if result.len > n: result.setLen(n)

proc scaled(xs: openArray[float]; fmt: proc (v: float): string {.nimcall.}): tuple[shares: seq[float], peak: string] =
  let peak = if xs.len > 0: max(xs) else: 0.0
  (xs.mapIt(if peak > 0: it / peak * 100 else: 0.0), fmt(peak))

proc diskPanel*(s: Snapshot; writes, reads: openArray[float]; top: openArray[ProcSnapshot];
                fahrenheit: bool): Panel =
  ## `writes` and `reads`: bytes/s, oldest first. `top`: from `topByDisk`.
  result = Panel(title: "Disk", total: "–")
  if s.systemDisk.isSome:
    let d = s.systemDisk.get
    result.total = fmtPct(usedPct(d))
    result.parts = @[PanelPart(percent: usedPct(d), color: pcBlue)]
    result.facts = @[
      PanelRow(label: "Free", value: fmtDisk(d.free.float, 1), symbol: "circle"),
      PanelRow(label: "Used", value: fmtDisk(d.used.float, 1), symbol: "circle.fill")]
  if s.drive.isSome:
    let d = s.drive.get
    result.facts.add PanelRow(label: "Write", value: fmtDiskRate(d.writeRate), symbol: "arrow.up")
    result.facts.add PanelRow(label: "Read", value: fmtDiskRate(d.readRate), symbol: "arrow.down")
    let (up, down) = (scaled(writes, fmtDiskRate), scaled(reads, fmtDiskRate))
    result.rates = PanelRates(up: up.shares, upPeak: up.peak, down: down.shares, downPeak: down.peak)
    result.details = @[
      PanelRow(label: "Total read:", value: fmtDisk(d.readTotal.float, 2)),
      PanelRow(label: "Total written:", value: fmtDisk(d.writeTotal.float, 2))]
    if d.temp.isSome:
      result.details.add PanelRow(label: "Temperature:", value: fmtTemp(d.temp.get, fahrenheit))
    if d.health.isSome:
      result.details.add PanelRow(label: "Health:", value: fmtPct(d.health.get))
  for p in top:
    result.procs.add PanelRow(label: p.name, value: fmtDiskRate(ioRate(p)), pid: p.pid)
  # Few processes use the disk at any moment: blanks keep the panel's height.
  while result.procs.len < panelDiskProcs:
    result.procs.add PanelRow(label: "–", value: "–")

# ---------------------------------------------------------------- network

proc fmtNetRate*(bytesPerSec: float): string =
  ## "2 KB/s", "3.2 MB/s": 1024-based, like the reading in the menu bar.
  let kb = round(bytesPerSec / 1024)
  if kb < 1000: $int(kb) & " KB/s"
  elif round(bytesPerSec / 1048576, 1) < 1000: formatFloat(max(bytesPerSec / 1048576, 1.0), ffDecimal, 1) & " MB/s"
  else: formatFloat(max(bytesPerSec / 1073741824, 1.0), ffDecimal, 1) & " GB/s"

proc flag*(country: string): string =
  ## "US" as its flag emoji: two regional indicator letters.
  result = ""
  if country.len != 2 or not country.allCharsInSet({'A'..'Z'}): return
  for c in country: result.add "\xF0\x9F\x87" & char(0xA6 + ord(c) - ord('A'))

proc wrapAddress(a: string): string =
  ## Long IPv6 addresses take two lines, split after a colon.
  if a.len <= 28: return a
  let i = a.rfind(':', last = 27)
  if i < 0: a else: a[0 .. i] & "\n" & a[i + 1 .. ^1]

proc netPanel*(s: Snapshot; ups, downs: openArray[float]; info: NetInfo): Panel =
  ## `ups` and `downs`: bytes/s, oldest first.
  result = Panel(title: "Network")
  for (label, rate, color) in [("Upload", s.net.txRate, pcRed), ("Download", s.net.rxRate, pcBlue)]:
    let v = fmtNetRate(rate).split(' ')
    result.speeds.add PanelRow(label: label, value: v[0], symbol: v[1], color: color)

  # One lost check is noise; two in a row is offline.
  let c = info.checks
  let online = c.len > 0 and (c[^1] >= 0 or (c.len > 1 and c[^2] >= 0))
  proc ms(v: float): string = (if online and v >= 0: formatFloat(v, ffDecimal, 2) & " ms" else: "–")
  let answered = c.filterIt(it >= 0)
  let recent = c[max(0, c.len - 12) .. ^1]   # the last minute
  result.facts = @[
    PanelRow(label: "Internet connection", symbol: "globe",
             value: if c.len == 0: "Checking…" elif online: "Online" else: "Offline"),
    PanelRow(label: "Latency", value: ms(if answered.len > 0: answered[^1] else: -1.0), symbol: "gauge"),
    PanelRow(label: "Jitter", value: ms(jitter(recent)), symbol: "waveform.path.ecg")]

  let (up, down) = (scaled(ups, fmtNetRate), scaled(downs, fmtNetRate))
  result.rates = PanelRates(up: up.shares, upPeak: up.peak, down: down.shares, downPeak: down.peak)
  for i in 0 ..< netHistory - min(c.len, netHistory): result.grid.add PanelPart(color: pcGray)
  for x in c: result.grid.add PanelPart(color: if x >= 0: pcGreen else: pcRed)

  result.details = @[
    PanelRow(label: "Total upload:", value: fmtMem(s.net.txTotal), color: pcRed),
    PanelRow(label: "Total download:", value: fmtMem(s.net.rxTotal), color: pcBlue)]
  if info.bsdName.len > 0:
    var rows = @[
      PanelRow(label: "Interface:", value: if info.interfaceName.len > 0:
                 info.interfaceName & " (" & info.bsdName & ")" else: info.bsdName),
      PanelRow(label: "Status:", value: if info.up: "Up" else: "Down")]
    if info.mac.len > 0: rows.add PanelRow(label: "Physical address:", value: info.mac)
    result.sections.add PanelSection(title: "Interface", rows: rows)
  var rows: seq[PanelRow] = @[]
  if info.localIp.len > 0: rows.add PanelRow(label: "Local IP:", value: wrapAddress(info.localIp))
  for p in info.publicIps:
    let f = flag(p.country)
    rows.add PanelRow(label: "Public IP:", value: wrapAddress(p.address) & (if f.len > 0: " " & f else: ""))
  if info.publicIps.len == 0:
    rows.add PanelRow(label: "Public IP:", value: if info.publicChecked: "Unavailable" else: "Checking…")
  result.sections.add PanelSection(title: "Address", rows: rows)

  for p in info.procs:
    result.procs.add PanelRow(label: p.name, value: fmtNetRate(p.rxRate), value2: fmtNetRate(p.txRate),
                              pid: p.pid)
  # Blanks until nettop has answered, so the panel doesn't change size.
  while result.procs.len < panelProcs:
    result.procs.add PanelRow(label: "–", value: "–", value2: "–")
