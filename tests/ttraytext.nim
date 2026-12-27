## The tray / menu bar text, built from hand-made snapshots.

import std/[options, unicode, unittest]
import ../src/loadline/[sysinfo, traytext]

proc snap(): Snapshot =
  result.cpu = CpuSnapshot(total: 12.6, freqAvg: some 2090.0, temp: some 39.0)
  result.mem = MemSnapshot(total: 48'u64 shl 30, used: 34'u64 shl 30 + 200'u64 shl 20)
  result.net = NetSnapshot(rxRate: 1536, txRate: 0)
  result.disks = @[DiskSnapshot(mount: "/Volumes/Backup", total: 100, used: 90),
                   DiskSnapshot(mount: "/", total: 1000, used: 616)]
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
    const all = TrayItems(cpu: true, ram: true, ssd: true, net: true)
    const fs = "\u2007"   # figure space
    check trayTitle(snap(), all) ==
      "CPU 13%  RAM 71%  SSD 62%  ↓ " & fs & fs & fs & "2 ↑ " & fs & fs & fs & "0 KB/s"
    check trayTooltip("Loadline", snap(), all) ==
      "Loadline · CPU 13% · RAM 71% · SSD 62% · ↓ 2 ↑ 0 KB/s"

  test "menu bar columns: upload above download":
    check trayCells(snap(), TrayItems(cpu: true, ram: true, ssd: true, net: true)) == @[
      TrayCell(top: "CPU", bottom: "13%"), TrayCell(top: "RAM", bottom: "71%"),
      TrayCell(top: "SSD", bottom: "62%"),
      TrayCell(top: "0 KB/s", bottom: "2 KB/s", rates: true)]
    check trayCells(snap(), TrayItems(ram: true)) == @[TrayCell(top: "RAM", bottom: "71%")]
    check trayCells(snap(), TrayItems()).len == 0

  test "only the chosen items are shown":
    check trayTitle(snap(), TrayItems(ram: true)) == "RAM 71%"
    check trayTitle(snap(), TrayItems(cpu: true, ssd: true)) == "CPU 13%  SSD 62%"
    check trayTitle(snap(), TrayItems()) == ""
    check trayTooltip("Loadline", snap(), TrayItems()) == "Loadline"

  test "the title keeps its width as numbers grow":
    var s = snap()
    s.cpu.total = 4
    s.net.rxRate = 5000 * 1024
    const all = TrayItems(cpu: true, ram: true, ssd: true, net: true)
    check trayTitle(s, all).runeLen == trayTitle(snap(), all).runeLen

  test "no disks, no SSD figure":
    var s = snap()
    s.disks = @[]
    check trayTitle(s, TrayItems(cpu: true, ssd: true)) == "CPU 13%"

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
