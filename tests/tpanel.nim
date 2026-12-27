## The CPU, RAM, disk and network panels' contents, built from hand-made snapshots.

import std/[options, sequtils, tables, unittest]
import ../src/loadline/[netinfo, panel, sysinfo]

proc snap(): Snapshot =
  result.uptime = 6 * 86400 + 6 * 3600 + 59
  result.load = @[2.62, 2.63, 2.284]
  result.cpu = CpuSnapshot(total: 9.2, user: 5.1, system: 4.1, idle: 90.8,
    cores: @[30.0, 8.0, 4.0, 0.0], temp: some 40.6, freqAvg: some 1359.2,
    groups: @[
      CoreGroup(kind: "E", name: "Efficiency", cores: @[0, 1], load: 19, freq: some 1463.0),
      CoreGroup(kind: "P", name: "Performance", cores: @[2, 3], load: 2, freq: none float)])
  for i in 1 .. 20:
    result.procs.add ProcSnapshot(pid: i, name: "p" & $i, cpu: 40.0 - i.float)

suite "cpu panel":
  test "uptime":
    check fmtUptimeLong(6 * 86400 + 6 * 3600) == "6 days, 6 hours"
    check fmtUptimeLong(86400 + 3600) == "1 day, 1 hour"
    check fmtUptimeLong(3 * 3600 + 61) == "3 hours, 1 minute"
    check fmtUptimeLong(59) == "0 minutes"

  test "hybrid CPU":
    let p = cpuPanel(snap(), [1.0, 2.0], fahrenheit = true)
    check p.total == "9%"
    check p.facts.mapIt(it.value) == @["105 °F", "1.36 GHz", "6 days, 6 hours"]
    check p.parts.mapIt((it.percent, it.color)) == @[(4.1, pcRed), (5.1, pcBlue)]
    check p.history == @[1.0, 2.0]
    check p.details.mapIt((it.label, it.value)) == @[("System:", "4%"), ("User:", "5%"),
      ("Idle:", "91%"), ("Efficiency cores:", "19%"), ("Performance cores:", "2%")]
    # The performance cores were asleep: no clock speed to show.
    check p.sections.len == 1 and p.sections[0].title == "Frequency"
    check p.sections[0].rows.mapIt((it.label, it.value)) == @[("All cores:", "1359 MHz"),
      ("Efficiency cores:", "1463 MHz")]
    check p.cores.mapIt(it.color) == @[pcTeal, pcTeal, pcIndigo, pcIndigo]
    check p.loads.mapIt(it.value) == @["2.62", "2.63", "2.28"]

  test "top processes, busiest first":
    let p = cpuPanel(snap(), [], fahrenheit = false)
    check p.procs.len == panelProcs
    check (p.procs[0].label, p.procs[0].value, p.procs[0].pid) == ("p1", "39.0%", 1)

  test "sections without data are empty":
    var s = snap()
    s.cpu.temp = none float
    s.cpu.freqAvg = none float
    s.cpu.groups = @[CoreGroup(name: "Cores", cores: @[0, 1, 2, 3], load: 9)]
    s.load = @[]
    s.procs = @[]
    let p = cpuPanel(s, [], fahrenheit = false)
    check p.facts.mapIt(it.label) == @["Uptime"]
    check p.sections.len == 0 and p.loads.len == 0 and p.procs.len == 0
    check p.details.len == 3
    check p.cores.len == 4

const MB = 1024'u64 * 1024

suite "ram panel":
  test "sizes":
    check fmtMem(0) == "0 KB"
    check fmtMem(575 * MB) == "575 MB"
    check fmtMem(36 * 1024 * MB + 184 * MB) == "36.18 GB"

  test "breakdown":
    var s: Snapshot
    s.mem = MemSnapshot(total: 1000 * MB, used: 750 * MB, split: some MemSplit(
      app: 450 * MB, wired: 80 * MB, compressed: 220 * MB, pressure: 32, level: "Normal"))
    let p = ramPanel(s, [74.0, 75.0], [])
    check p.total == "75%"
    check p.facts.mapIt((it.label, it.value)) ==
      @[("Usage", "750 MB"), ("Memory pressure", "32%"), ("Swap", "0 KB")]
    check p.parts.mapIt(it.color) == @[pcBlue, pcOrange, pcPink]
    check abs(p.parts.mapIt(it.percent).foldl(a + b) - 75) < 1e-9
    check p.bar
    check p.details.mapIt((it.label, it.value)) == @[("Used:", "750 MB"), ("App:", "450 MB"),
      ("Wired:", "80 MB"), ("Compressed:", "220 MB"), ("Free:", "250 MB"),
      ("Memory pressure:", "Normal")]

  test "no breakdown":
    var s: Snapshot
    s.mem = MemSnapshot(total: 1000 * MB, used: 750 * MB)
    let p = ramPanel(s, [], [])
    check p.parts.len == 1
    check p.details.mapIt(it.label) == @["Used:", "Free:"]

  test "top processes by footprint, or resident size where that is unknown":
    let procs = [ProcSnapshot(pid: 1, name: "a", mem: 900 * MB, footprint: 100 * MB),
                 ProcSnapshot(pid: 2, name: "b", mem: 200 * MB),
                 ProcSnapshot(pid: 3, name: "c", mem: 10 * MB, footprint: 300 * MB)]
    check topByMemory(procs).mapIt(it.pid) == @[3, 2, 1]
    check topByMemory(procs, 1).len == 1
    check ramPanel(Snapshot(), [], topByMemory(procs)).procs.mapIt(it.value) ==
      @["300 MB", "200 MB", "100 MB"]

suite "disk panel":
  test "sizes and rates, in decimal units":
    check fmtDisk(1.022e12, 1) == "1.0 TB"
    check fmtDisk(973.1e9, 1) == "973.1 GB"
    check fmtDisk(999.96e9, 1) == "1.0 TB"
    check fmtDisk(1.0833e12, 2) == "1.08 TB"
    check fmtDisk(923.354e9, 2) == "923.35 GB"
    check fmtDiskRate(0) == "0 KB/s"
    check fmtDiskRate(173e3) == "173 KB/s"
    check fmtDiskRate(999.7e3) == "1.0 MB/s"
    check fmtDiskRate(7.1e6) == "7.1 MB/s"
    check fmtDiskRate(293e6) == "293 MB/s"
    check fmtDiskRate(999.7e6) == "1.0 GB/s"

  proc snap(): Snapshot =
    result.disks = @[DiskSnapshot(mount: "/", total: 2000, used: 980, free: 1020)]
    result.drive = some DriveSnapshot(readRate: 173e3, writeRate: 8e3, readTotal: 1_080_000_000_000'u64,
                                      writeTotal: 923_350_000_000'u64, temp: some 28.85, health: some 97.0)

  test "startup drive":
    let p = diskPanel(snap(), [0.0, 5e6, 7.1e6], [293e6, 0.0, 0.0], [], fahrenheit = true)
    check p.total == "49%"
    check p.facts.mapIt(it.label) == @["Free", "Used", "Write", "Read"]
    check p.facts[2].value == "8 KB/s" and p.facts[3].value == "173 KB/s"
    check p.rates.up[0] == 0 and p.rates.up[2] == 100 and p.rates.down == @[100.0, 0.0, 0.0]
    check (p.rates.upPeak, p.rates.downPeak) == ("7.1 MB/s", "293 MB/s")
    check p.details.mapIt((it.label, it.value)) == @[("Total read:", "1.08 TB"),
      ("Total written:", "923.35 GB"), ("Temperature:", "84 °F"), ("Health:", "97%")]

  test "an idle drive, one without SMART data, and none at all":
    var s = snap()
    s.drive = some DriveSnapshot()
    let idle = diskPanel(s, [0.0, 0.0], [0.0, 0.0], [], fahrenheit = false)
    check idle.rates.up == @[0.0, 0.0] and idle.details.len == 2
    let none = diskPanel(Snapshot(), [], [], [], fahrenheit = false)
    check none.facts.len == 0 and none.details.len == 0 and none.rates.up.len == 0

  test "only active processes, padded with blanks":
    let procs = [ProcSnapshot(pid: 1, name: "idle", diskRead: some 0.0, diskWrite: some 0.0),
                 ProcSnapshot(pid: 2, name: "unreadable"),
                 ProcSnapshot(pid: 3, name: "b", diskRead: some 20e3, diskWrite: some 5e3),
                 ProcSnapshot(pid: 4, name: "a", diskRead: some 143e3, diskWrite: some 0.0)]
    let p = diskPanel(snap(), [], [], topByDisk(procs), fahrenheit = false)
    check p.procs.len == panelDiskProcs
    check p.procs.mapIt((it.label, it.value))[0 .. 2] == @[("a", "143 KB/s"), ("b", "25 KB/s"), ("–", "–")]

suite "network panel":
  proc snap(): Snapshot =
    result.net = NetSnapshot(rxRate: 2048, txRate: 3.2 * 1048576, rxTotal: 6498111604326'u64,
                             txTotal: 5 * 1024 * MB)
  proc info(): NetInfo =
    NetInfo(checks: @[30.0, 34.0, -1.0, 31.52], bsdName: "en7", interfaceName: "Ethernet",
            mac: "00:00:5e:00:53:01", localIp: "192.0.2.5", up: true, publicChecked: true,
            publicIps: @[PublicIp(address: "198.51.100.7", country: "US"),
                         PublicIp(address: "2001:db8:1111:2222:3333:4444:5555:6666")],
            procs: @[NetProc(pid: 7, name: "curl", rxRate: 4096, txRate: 1024)])

  test "rates":
    check fmtNetRate(0) == "0 KB/s"
    check fmtNetRate(999 * 1024) == "999 KB/s"
    check fmtNetRate(1000 * 1024) == "1.0 MB/s"
    check fmtNetRate(4.5 * 1048576) == "4.5 MB/s"
    check fmtNetRate(1023.0 * 1048576) == "1.0 GB/s"

  test "flags":
    check flag("US") == "🇺🇸"
    check flag("") == "" and flag("T1") == ""   # Cloudflare's code for Tor

  test "nettop output":
    let t = parseNettop(",bytes_in,bytes_out,\nGoogle Chrome H.4344,10,20,\ncom.apple.x.9,1,2,\nbad\n")
    check t.len == 2
    check (t[4344].name, t[4344].rxTotal, t[4344].txTotal) == ("Google Chrome H", 10'u64, 20'u64)
    check t[9].name == "com.apple.x"

  test "jitter skips lost checks":
    check jitter([30.0, 34.0, -1.0, 32.0]) == 3.0
    check jitter([30.0]) == -1 and jitter([]) == -1

  test "online":
    let p = netPanel(snap(), [0.0, 1048576.0], [2048.0, 0.0], info())
    check p.speeds.mapIt((it.label, it.value, it.symbol)) ==
      @[("Upload", "3.2", "MB/s"), ("Download", "2", "KB/s")]
    check p.facts.mapIt(it.value)[0 .. 1] == @["Online", "31.52 ms"]
    check p.rates.upPeak == "1.0 MB/s"
    check p.grid.len == netHistory
    check p.grid[^4 .. ^1].mapIt(it.color) == @[pcGreen, pcGreen, pcRed, pcGreen]
    check p.grid[0].color == pcGray
    check p.details.mapIt(it.value) == @["5.00 GB", "5.91 TB"]
    check p.sections.mapIt(it.title) == @["Interface", "Address"]
    check p.sections[0].rows[0].value == "Ethernet (en7)"
    check p.sections[1].rows.mapIt(it.value) == @["192.0.2.5", "198.51.100.7 🇺🇸",
      "2001:db8:1111:2222:3333:\n4444:5555:6666"]
    check (p.procs[0].value, p.procs[0].value2) == ("4 KB/s", "1 KB/s")
    check p.procs.len == panelProcs

  test "one lost check is not offline, two are":
    var i = info()
    i.checks = @[30.0, -1.0]
    check netPanel(snap(), [], [], i).facts[0].value == "Online"
    i.checks = @[30.0, -1.0, -1.0]
    check netPanel(snap(), [], [], i).facts.mapIt(it.value) == @["Offline", "–", "–"]

  test "nothing known yet":
    let p = netPanel(snap(), [], [], NetInfo())
    check p.facts[0].value == "Checking…"
    check p.sections.len == 1 and p.sections[0].rows[0].value == "Checking…"
