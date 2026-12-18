## The text shown by the tray / menu bar icon, built from a snapshot.
## Kept apart from the native code so it can be unit tested; the number
## formats match the page's (src/ui/app.js).

import std/[math, options, sequtils, strutils]
import sysinfo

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

proc memPct(m: MemSnapshot): float =
  if m.total == 0: 0.0 else: m.used.float / m.total.float * 100

proc trayTitle*(s: Snapshot): string =
  ## Next to the icon: CPU load, which is what a glance at the bar is for.
  fmtPct(s.cpu.total)

proc trayTooltip*(appName: string; s: Snapshot): string =
  appName & " · CPU " & fmtPct(s.cpu.total) & " · Memory " & fmtPct(memPct(s.mem))

proc trayLines*(s: Snapshot; fahrenheit: bool): seq[string] =
  ## The summary at the top of the tray menu, one line per resource.
  var cpu = "CPU  " & fmtPct(s.cpu.total)
  if s.cpu.freqAvg.isSome: cpu.add " · " & fmtFreq(s.cpu.freqAvg.get)
  if s.cpu.temp.isSome: cpu.add " · " & fmtTemp(s.cpu.temp.get, fahrenheit)
  result.add cpu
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
