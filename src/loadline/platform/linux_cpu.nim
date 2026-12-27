## Linux CPU details from sysfs: core kinds, current frequency and temperature.
## Every proc takes `sysRoot` so the tests can point it at a fake tree.
##
## * kinds: Intel hybrid CPUs list their P and E cores in
##   /sys/devices/cpu_core/cpus and /sys/devices/cpu_atom/cpus; ARM big.LITTLE
##   systems give each core a relative `cpu_capacity` (lowest = efficiency)
## * frequency: cpufreq `scaling_cur_freq` (kHz)
## * temperature: the CPU package sensor from hwmon (coretemp, k10temp, ...),
##   falling back to a CPU thermal zone

import std/[algorithm, os, strutils]
import ../types

proc readTrim(path: string): string =
  try: readFile(path).strip except IOError, OSError: ""

proc readInt(path: string): int64 =
  try: parseBiggestInt(readTrim(path)) except ValueError: -1

proc parseCpuList*(s: string): seq[int] =
  ## "0-3,8,10-11" -> @[0, 1, 2, 3, 8, 10, 11]
  for part in s.strip.split(','):
    if part.len == 0: continue
    let r = part.split('-')
    try:
      if r.len == 2:
        let (first, last) = (parseInt(r[0]), parseInt(r[1]))
        if first >= 0 and last < 65536:   # more than any machine has
          for i in first .. last: result.add i
      else:
        result.add parseInt(r[0])
    except ValueError: discard

proc coreKinds*(cpuCount: int; sysRoot = "/sys"): seq[CoreKind] =
  ## One kind per logical CPU, or empty when every core is the same kind.
  let pList = parseCpuList(readTrim(sysRoot / "devices/cpu_core/cpus"))
  let eList = parseCpuList(readTrim(sysRoot / "devices/cpu_atom/cpus"))
  if pList.len > 0 and eList.len > 0:
    result = newSeq[CoreKind](cpuCount)
    for i in pList:
      if i < cpuCount: result[i] = ckPerformance
    for i in eList:
      if i < cpuCount: result[i] = ckEfficiency
    return
  var caps = newSeq[int64](cpuCount)
  for i in 0 ..< cpuCount:
    caps[i] = readInt(sysRoot / "devices/system/cpu/cpu" & $i & "/cpu_capacity")
  if caps.len == 0 or caps.min < 0 or caps.min == caps.max: return
  let lowest = caps.min
  for c in caps:
    result.add(if c == lowest: ckEfficiency else: ckPerformance)

proc cpuFreqs*(cpuCount: int; sysRoot = "/sys"): seq[float] =
  ## MHz per logical CPU; empty when cpufreq isn't available (most VMs).
  var any = false
  result = newSeq[float](cpuCount)
  for i in 0 ..< cpuCount:
    let khz = readInt(sysRoot / "devices/system/cpu/cpu" & $i & "/cpufreq/scaling_cur_freq")
    result[i] = if khz > 0: khz.float / 1000 else: -1.0
    any = any or khz > 0
  if not any: result.setLen 0

proc cpuTemp*(sysRoot = "/sys"): float =
  ## °C, or -1 when no CPU sensor is found.
  const
    # hwmon driver name -> preferred sensor labels (first match wins)
    drivers = [("coretemp", @["Package id 0"]), ("k10temp", @["Tdie", "Tctl"]),
               ("zenpower", @["Tdie", "Tctl"]), ("cpu_thermal", @[""]),
               ("soc_thermal", @[""])]
  var hwmons: seq[string]
  for dir in walkDirs(sysRoot / "class/hwmon/hwmon*"): hwmons.add dir
  hwmons.sort()
  for (driver, labels) in drivers:
    for dir in hwmons:
      if readTrim(dir / "name") != driver: continue
      for want in labels:
        for i in 1 .. 64:
          let input = dir / "temp" & $i & "_input"
          if not fileExists(input): continue
          if want.len == 0 or readTrim(dir / "temp" & $i & "_label") == want:
            let milli = readInt(input)
            if milli > 0: return milli.float / 1000
      let first = readInt(dir / "temp1_input")
      if first > 0: return first.float / 1000
  for dir in walkDirs(sysRoot / "class/thermal/thermal_zone*"):
    let kind = readTrim(dir / "type")
    if kind in ["x86_pkg_temp", "cpu-thermal", "cpu_thermal", "soc_thermal"]:
      let milli = readInt(dir / "temp")
      if milli > 0: return milli.float / 1000
  -1.0
