## Sanity checks for the system-info backend on whatever OS runs the tests.
## No window is opened, so these also run headless in CI.

import std/[options, os, unittest]
import ../src/loadline/sysinfo

# The sampler thread (sampling.nim) calls `sample`, so it must stay GC-safe on
# every OS. This fails to compile otherwise, including under
# `nim check --os:linux|windows` from another OS (`just check`).
proc sampleOffThread(s: var Sampler): Snapshot {.gcsafe, used.} = s.sample()

suite "static info":
  let info = staticInfo()

  test "identifies the machine":
    check info.osName.len > 0
    check info.kernel.len > 0
    check info.cpuModel.len > 0

  test "core counts are sane":
    check info.logicalCores >= 1
    check info.physicalCores in 1 .. info.logicalCores

  test "reports installed memory":
    check info.totalMemory > 64'u64 * 1024 * 1024

suite "sampling":
  var s: Sampler
  let first = s.sample()
  sleep 500
  let snap = s.sample()

  test "first sample has zero rates":
    check first.cpu.total == 0.0
    check first.net.rxRate == 0.0

  test "cpu percentages are within 0..100":
    let total = snap.cpu.total
    check total >= 0.0 and total <= 100.0
    check snap.cpu.cores.len == staticInfo().logicalCores
    for c in snap.cpu.cores:
      check c >= 0.0 and c <= 100.0

  test "user + system + idle add up to 100 and busy = user + system":
    let c = snap.cpu
    let (u, sy, idle) = (c.user, c.system, c.idle)
    check abs(u + sy + idle - 100.0) < 0.01
    check abs(c.total - (u + sy)) < 0.01

  test "core groups cover every core exactly once":
    var seen: seq[int]
    for g in snap.cpu.groups:
      check g.kind in ["", "E", "P"]
      check g.load in 0.0 .. 100.0
      for i in g.cores: seen.add i
    check seen.len == snap.cpu.cores.len
    for i in 0 ..< seen.len: check i in seen

  test "frequency and temperature are plausible when reported":
    let c = snap.cpu
    for f in c.freq:
      if f.isSome: check f.get in 100.0 .. 10_000.0
    if c.freqAvg.isSome: check c.freqAvg.get in 100.0 .. 10_000.0
    if c.temp.isSome: check c.temp.get in 5.0 .. 130.0

  test "memory adds up":
    let mem = snap.mem
    check mem.total > 0
    check mem.used <= mem.total
    check mem.used + mem.available == mem.total
    when defined(macosx):
      check mem.split.isSome
      let x = mem.split.get
      check min(x.app + x.wired + x.compressed, mem.total) == mem.used
      check x.pressure in 0.0 .. 100.0
    if snap.drive.isSome:   # virtual machines may not have one
      let d = snap.drive.get
      check d.readRate >= 0 and d.writeRate >= 0
      if d.temp.isSome: check d.temp.get in 0.0 .. 120.0
      if d.health.isSome: check d.health.get in 0.0 .. 100.0

  test "at least one disk with consistent numbers":
    check snap.disks.len >= 1
    for d in snap.disks:
      check d.total > 0
      check d.used + d.free <= d.total + 1

  test "processes are listed, including this test":
    check snap.procCount >= snap.procVisible
    check snap.procVisible >= 1
    var found = false
    var s2: Sampler
    discard s2.sample()
    let all = s2.sample(topN = high(int))
    for p in all.procs:
      if p.pid == getCurrentProcessId(): found = true
      check p.cpu >= 0.0
    check found

  test "network rates are never negative":
    check snap.net.rxRate >= 0.0
    check snap.net.txRate >= 0.0

  test "uptime is positive":
    check snap.uptime > 0.0

suite "gpu":
  var s: Sampler
  discard s.sample()
  let gpus = s.sample().gpus

  test "every reported GPU has sane values (none is fine too)":
    for g in gpus:
      check g.name.len > 0
      if g.util.isSome:
        check g.util.get in 0.0 .. 100.0
      if g.memUsed.isSome and g.memTotal.isSome:
        check g.memUsed.get <= g.memTotal.get
      if g.unified:
        check g.memTotal.isNone   # unified memory has no separate VRAM size

when defined(macosx) and defined(arm64):
  import std/[osproc, strutils]
  # CI's macOS runners are VMs, which may not expose an Apple GPU.
  let inVm = execProcess("sysctl -n kern.hv_vmm_present").strip == "1"

  suite "gpu (Apple Silicon)":
    test "the SoC GPU is reported separately from the CPU":
      if inVm:
        skip()   # marks the test skipped; it doesn't return
      else:
        var s: Sampler
        let gpus = s.sample().gpus
        check gpus.len >= 1
        if gpus.len >= 1:
          check gpus[0].vendor == "Apple"
          check gpus[0].unified
          check gpus[0].util.isSome

  suite "cpu (Apple Silicon)":
    test "efficiency and performance cores, clock speed and die temperature":
      if inVm:
        skip()
      else:
        let info = staticInfo()
        check info.coreKinds.len == info.logicalCores
        check ckEfficiency in info.coreKinds and ckPerformance in info.coreKinds
        var s: Sampler
        discard s.sample()
        sleep 300
        let c = s.sample().cpu
        check c.groups.len == 2
        check c.freq.len == info.logicalCores
        check c.freqAvg.isSome   # something always runs, e.g. this test
        check c.temp.isSome

when not defined(windows):
  import std/tempfiles
  import ../src/loadline/platform/[linux_gpu, linux_cpu]

  suite "linux gpu reader (fake sysfs)":
    let root = createTempDir("loadline", "sys")
    let pciIds = root / "pci.ids"
    writeFile pciIds, "# test\n1002  Advanced Micro Devices, Inc. [AMD/ATI]\n" &
      "\t73df  Navi 22 [Radeon RX 6700/6700 XT/6750 XT]\n" &
      "8086  Intel Corporation\n\t46a6  Alder Lake-P GT2 [Iris Xe Graphics]\n"
    proc card(name: string; files: openArray[(string, string)]) =
      let dev = root / "class" / "drm" / name / "device"
      createDir(dev)
      for (f, v) in files:
        createDir(parentDir(dev / f))
        writeFile(dev / f, v & "\n")
    card "card0", [("class", "0x030000"), ("vendor", "0x1002"), ("device", "0x73df"),
                   ("gpu_busy_percent", "37"), ("mem_info_vram_used", "1073741824"),
                   ("mem_info_vram_total", "12884901888"),
                   ("hwmon/hwmon3/temp1_input", "54000")]
    card "card0-HDMI-A-1", [("class", "0x030000"), ("vendor", "0x1002")]  # connector
    card "card1", [("class", "0x030000"), ("vendor", "0x1af4"), ("device", "0x1050")]  # virtio
    card "card2", [("class", "0x030000"), ("vendor", "0x8086"), ("device", "0x46a6")]
    card "renderD128", [("class", "0x030000"), ("vendor", "0x1002")]
    let found = readGpus(sysRoot = root, pciIds = pciIds, useNvml = false)

    test "finds AMD and Intel, skips connectors, render nodes and virtual adapters":
      check found.len == 2

    test "AMD: name from pci.ids, load, VRAM and temperature":
      let amd = found[0]
      check amd.vendor == "AMD"
      check amd.name == "AMD Radeon RX 6700/6700 XT/6750 XT"
      check amd.utilization == 37.0
      check amd.memUsed == 1073741824'u64
      check amd.memTotal == 12884901888'u64
      check not amd.unified
      check amd.temperature == 54.0

    test "Intel: named, load reported as unknown":
      let intel = found[1]
      check intel.name == "Intel Iris Xe Graphics"
      check intel.utilization == -1.0

    removeDir(root)

  suite "linux cpu reader (fake sysfs)":
    let root = createTempDir("loadline", "sys")
    proc put(path, value: string) =
      createDir(parentDir(root / path))
      writeFile(root / path, value & "\n")

    test "cpu lists":
      check parseCpuList("0-3,8,10-11") == @[0, 1, 2, 3, 8, 10, 11]
      check parseCpuList("") == newSeq[int]()

    test "Intel hybrid: P cores from cpu_core, E cores from cpu_atom":
      put "devices/cpu_core/cpus", "0-3"
      put "devices/cpu_atom/cpus", "4-5"
      check coreKinds(6, root) == @[ckPerformance, ckPerformance, ckPerformance,
                                    ckPerformance, ckEfficiency, ckEfficiency]
      removeDir(root / "devices/cpu_core")
      removeDir(root / "devices/cpu_atom")

    test "ARM big.LITTLE: lowest cpu_capacity is efficiency; uniform means none":
      for i, cap in [446, 446, 1024, 1024]:
        put "devices/system/cpu/cpu" & $i & "/cpu_capacity", $cap
      check coreKinds(4, root) == @[ckEfficiency, ckEfficiency, ckPerformance, ckPerformance]
      put "devices/system/cpu/cpu0/cpu_capacity", "1024"
      put "devices/system/cpu/cpu1/cpu_capacity", "1024"
      check coreKinds(4, root).len == 0

    test "frequency from cpufreq, in MHz":
      put "devices/system/cpu/cpu0/cpufreq/scaling_cur_freq", "2400000"
      put "devices/system/cpu/cpu1/cpufreq/scaling_cur_freq", "800000"
      check cpuFreqs(3, root) == @[2400.0, 800.0, -1.0]
      check cpuFreqs(1, root / "nowhere").len == 0

    test "temperature: package sensor preferred, thermal zone as fallback":
      put "class/thermal/thermal_zone0/type", "x86_pkg_temp"
      put "class/thermal/thermal_zone0/temp", "61000"
      check cpuTemp(root) == 61.0
      put "class/hwmon/hwmon0/name", "acpitz"
      put "class/hwmon/hwmon0/temp1_input", "30000"
      put "class/hwmon/hwmon1/name", "coretemp"
      put "class/hwmon/hwmon1/temp1_input", "55000"
      put "class/hwmon/hwmon1/temp1_label", "Core 0"
      put "class/hwmon/hwmon1/temp2_input", "58000"
      put "class/hwmon/hwmon1/temp2_label", "Package id 0"
      check cpuTemp(root) == 58.0
      check cpuTemp(root / "nowhere") == -1.0

    removeDir(root)
