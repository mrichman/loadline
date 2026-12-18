## The terminal dashboard's frames: they must fit any terminal size.

import std/[options, sequtils, strutils, unicode, unittest]
import ../src/loadline/[sysinfo, tuiview]

proc visible(s: string): string =
  ## Strips the ANSI color codes.
  var i = 0
  while i < s.len:
    if s[i] == '\e':
      while i < s.len and s[i] != 'm': inc i
    else: result.add s[i]
    inc i

proc state(): TuiState =
  result = TuiState(appName: "Loadline", version: "9.9.9", intervalMs: 1000, ready: true,
                    info: SystemInfo(hostname: "a-rather-long-host-name.example.com",
                                     os: "TestOS 15", coreKinds: "EEPP"))
  result.snap.uptime = 90061
  result.snap.load = @[1.0, 2.0, 3.0]
  result.snap.cpu = CpuSnapshot(total: 93, user: 80, system: 13, cores: @[90.0, 95, 10, 0],
                                groups: @[CoreGroup(kind: "E", name: "Efficiency", cores: @[0, 1],
                                                    load: 92, freq: some 2400.0),
                                          CoreGroup(kind: "P", name: "Performance", cores: @[2, 3],
                                                    load: 5)],
                                freqAvg: some 2400.0, temp: some 70.0)
  result.snap.mem = MemSnapshot(total: 16'u64 shl 30, used: 12'u64 shl 30, swapTotal: 1 shl 30)
  result.snap.gpus = @[GpuSnapshot(name: "A GPU", util: some 40.0),
                       GpuSnapshot(name: "Another GPU")]
  result.snap.disks = @[DiskSnapshot(mount: "/", total: 100, used: 95),
                        DiskSnapshot(mount: "/data", total: 100, used: 10)]
  for i in 0 ..< 50:
    result.snap.procs.add ProcSnapshot(pid: 1000 + i, name: "process-with-a-long-name-" & $i,
                                       cpu: float(50 - i), mem: uint64(i) * 1_000_000)
  for i in 0 ..< 400: result.pushHistory()

suite "terminal dashboard":
  test "frames fit every terminal size":
    let st = state()
    for w in [50, 61, 80, 120, 250]:
      for h in [12, 17, 24, 60]:
        let f = st.frame(w, h)
        check f.len <= h
        for l in f: check l.visible.runeLen <= w

  test "short terminals keep the essentials and at least three processes":
    let f = state().frame(80, 12, color = false)
    check f[0].startsWith("Loadline")
    check f.anyIt(it.startsWith("CPU"))
    check f.anyIt(it.startsWith("MEM"))
    check f[^1].contains("quit")
    check f.countIt(it.contains("process-with-a-long-name")) >= 3

  test "no color means no escape codes":
    check state().frame(100, 30, color = false).allIt('\e' notin it)
    check state().frame(100, 30).anyIt('\e' in it)

  test "sorting by memory":
    var st = state()
    st.sortByMem = true
    let f = st.frame(100, 30, color = false)
    let first = f.filterIt(it.contains("process-with")).mapIt(strutils.splitWhitespace(it)[1])
    check first[0] == "process-with-a-long-name-49"

  test "too small, and before the first sample":
    check state().frame(40, 10)[0].startsWith("Terminal too small")
    var st = state()
    st.ready = false
    check st.frame(80, 24, color = false).anyIt(it.startsWith("Sampling"))

  test "uptime":
    check fmtUptime(59) == "0m 59s"
    check fmtUptime(3_700) == "1h 1m"
    check fmtUptime(90_061) == "1d 1h 1m"
