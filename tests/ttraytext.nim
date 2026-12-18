## The tray / menu bar text, built from hand-made snapshots.

import std/[options, unittest]
import ../src/loadline/[sysinfo, traytext]

proc snap(): Snapshot =
  result.cpu = CpuSnapshot(total: 12.6, freqAvg: some 2090.0, temp: some 39.0)
  result.mem = MemSnapshot(total: 48'u64 shl 30, used: 34'u64 shl 30 + 200'u64 shl 20)
  result.net = NetSnapshot(rxRate: 1536, txRate: 0)
  result.load = @[2.456, 3.1, 3.734]
  result.gpus = @[GpuSnapshot(name: "No load figure"),
                  GpuSnapshot(name: "GPU", util: some 21.4, temp: some 50.0)]

suite "tray text":
  test "byte sizes match the page's format":
    check fmtBytes(0) == "0 B"
    check fmtBytes(512) == "512 B"
    check fmtBytes(1536) == "1.5 KB"
    check fmtBytes(48.0 * 1024 * 1024 * 1024) == "48.0 GB"
    check fmtBytes(931.0 * 1024 * 1024 * 1024) == "931 GB"
    check fmtRate(2048) == "2.0 KB/s"

  test "temperatures and clocks":
    check fmtTemp(39, fahrenheit = false) == "39 °C"
    check fmtTemp(39, fahrenheit = true) == "102 °F"
    check fmtFreq(2090) == "2.09 GHz"
    check fmtFreq(800) == "800 MHz"

  test "title and tooltip":
    check trayTitle(snap()) == "13%"
    check trayTooltip("Loadline", snap()) == "Loadline · CPU 13% · Memory 71%"

  test "summary lines":
    check trayLines(snap(), fahrenheit = false) == @[
      "CPU  13% · 2.09 GHz · 39 °C",
      "Memory  71% · 34.2 GB of 48.0 GB",
      "GPU  21% · 50 °C",
      "Network  ↓ 1.5 KB/s  ↑ 0 B/s",
      "Load  2.46  3.10  3.73"]

  test "unknowns are left out":
    var s = snap()
    s.cpu.freqAvg = none float
    s.cpu.temp = none float
    s.gpus = @[]
    s.load = @[]   # Windows has no load average
    let lines = trayLines(s, fahrenheit = true)
    check lines[0] == "CPU  13%"
    check lines.len == 3
