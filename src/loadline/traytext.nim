## The text shown by the tray / menu bar icon, built from a snapshot.
## Kept apart from the native code so it can be unit tested; the number
## formats match the page's (src/ui/app.js).

when defined(nimony):
  {.feature: "v2".}

import std/[math, options, sequtils, strutils, unicode]
import sysinfo

type TrayItems* = object
  ## Which readings the icon shows; each has a switch in Settings.
  cpu*, ram*, ssd*, net*: bool

type TrayCell* = object
  ## One two-line column of the macOS menu bar item: a label above its value,
  ## or (`rates`) the upload rate above the download rate.
  top*, bottom*: string
  rates*: bool

const units = ["B", "KB", "MB", "GB", "TB"]

proc fmtBytes*(n: float): string =
  ## 1024-based, one decimal below 100: "512 B", "1.5 KB", "34.2 GB", "931 GB".
  if n < 1: return "0 B"
  let i = min(int(floor(ln(n) / ln(1024.0))), units.high)
  let v = n / pow(1024.0, float(i))
  # formatFloat with 0 digits leaves a trailing "." ("512."), hence round.
  let num = if i == 0 or v >= 100: $int(round(v)) else: formatFloat(v, ffDecimal, 1)
  num & " " & units[i]

proc fmtRate*(n: float): string = fmtBytes(n) & "/s"

proc fmtPct*(v: float): string = $int(round(v)) & "%"

proc fmtTemp*(celsius: float; fahrenheit: bool): string =
  let v = if fahrenheit: celsius * 9 / 5 + 32 else: celsius
  $int(round(v)) & (if fahrenheit: " °F" else: " °C")

proc fmtFreq*(mhz: float): string =
  if mhz >= 1000: formatFloat(mhz / 1000, ffDecimal, 2) & " GHz"
  else: $int(round(mhz)) & " MHz"

proc memPct*(m: MemSnapshot): float =
  if m.total == 0: 0.0 else: m.used.float / m.total.float * 100

proc systemDisk*(s: Snapshot): Option[DiskSnapshot] =
  ## "/", or the first drive on Windows.
  result = none[DiskSnapshot]()
  for d in s.disks:
    if d.mount == "/": return some d
  if s.disks.len > 0: result = some s.disks[0]

proc usedPct*(d: DiskSnapshot): float =
  if d.total == 0: 0.0 else: d.used.float / d.total.float * 100

proc ssdPct(s: Snapshot): Option[float] = s.systemDisk.map(usedPct)

proc fmtKB(bytesPerSec: float): string = $int(round(bytesPerSec / 1024))

proc trayTitle*(s: Snapshot; show: TrayItems): string =
  ## Next to the icon, e.g. "CPU 13%  RAM 71%  SSD 62%  ↓  240 ↑   12 KB/s".
  ## Numbers are padded with figure spaces (as wide as a digit), so the icons
  ## beside this one don't shift with every sample.
  proc pad(num: string; width: Natural): string = unicode.align(num, width, "\u2007".runeAt(0))
  var parts: seq[string] = @[]
  if show.cpu: parts.add "CPU " & pad(fmtPct(s.cpu.total), 3)
  if show.ram: parts.add "RAM " & pad(fmtPct(memPct(s.mem)), 3)
  let ssd = ssdPct(s)
  if show.ssd and ssd.isSome: parts.add "SSD " & pad(fmtPct(ssd.get), 3)
  if show.net:
    parts.add "↓ " & pad(fmtKB(s.net.rxRate), 4) & " ↑ " & pad(fmtKB(s.net.txRate), 4) & " KB/s"
  parts.join("  ")

proc trayCells*(s: Snapshot; show: TrayItems): seq[TrayCell] =
  ## The readings of `trayTitle` as columns, for macOS.
  result = @[]
  if show.cpu: result.add TrayCell(top: "CPU", bottom: fmtPct(s.cpu.total))
  if show.ram: result.add TrayCell(top: "RAM", bottom: fmtPct(memPct(s.mem)))
  let ssd = ssdPct(s)
  if show.ssd and ssd.isSome: result.add TrayCell(top: "SSD", bottom: fmtPct(ssd.get))
  if show.net:
    result.add TrayCell(top: fmtKB(s.net.txRate) & " KB/s", bottom: fmtKB(s.net.rxRate) & " KB/s",
                        rates: true)

proc trayTooltip*(appName: string; s: Snapshot; show: TrayItems): string =
  ## The same readings for Windows, whose tray icons have no text beside them.
  result = appName
  if show.cpu: result.add " · CPU " & fmtPct(s.cpu.total)
  if show.ram: result.add " · RAM " & fmtPct(memPct(s.mem))
  let ssd = ssdPct(s)
  if show.ssd and ssd.isSome: result.add " · SSD " & fmtPct(ssd.get)
  if show.net:
    result.add " · ↓ " & fmtKB(s.net.rxRate) & " ↑ " & fmtKB(s.net.txRate) & " KB/s"

proc trayLines*(s: Snapshot; fahrenheit: bool): seq[string] =
  ## The summary at the top of the tray menu, one line per resource.
  var cpu = "CPU  " & fmtPct(s.cpu.total)
  if s.cpu.freqAvg.isSome: cpu.add " · " & fmtFreq(s.cpu.freqAvg.get)
  if s.cpu.temp.isSome: cpu.add " · " & fmtTemp(s.cpu.temp.get, fahrenheit)
  result = @[cpu]
  result.add "Memory  " & fmtPct(memPct(s.mem)) & " · " & fmtBytes(s.mem.used.float) &
             " of " & fmtBytes(s.mem.total.float)
  for g in s.gpus:
    if g.util.isSome:
      result.add "GPU  " & fmtPct(g.util.get) &
                 (if g.temp.isSome: " · " & fmtTemp(g.temp.get, fahrenheit) else: "")
      break   # the first GPU with a load figure; the window lists them all
  result.add "Network  ↓ " & fmtRate(s.net.rxRate) & "  ↑ " & fmtRate(s.net.txRate)
  if s.load.len == 3:
    result.add "Load  " & s.load.mapIt(formatFloat(it, ffDecimal, 2)).join("  ")
