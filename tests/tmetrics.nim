## Prometheus output for a hand-made snapshot: names, units, labels, and that
## the text is well formed (every sample belongs to a declared family).

import std/[options, sequtils, strutils, tables, unittest]
import ../src/loadline/[sysinfo, metrics]

let info = SystemInfo(hostname: "host \"one\"", os: "TestOS 1", kernel: "k\\1", arch: "arm64",
                      cpuModel: "CPU\nX", logicalCores: 2, physicalCores: 2,
                      totalMemory: 8'u64 shl 30, coreKinds: "EP")

proc snap(): Snapshot =
  result.uptime = 3600
  result.load = @[1.5, 1.0, 0.5]
  result.cpu = CpuSnapshot(total: 25, user: 20, system: 5, idle: 75, cores: @[40.0, 10.0],
                           groups: @[CoreGroup(kind: "E", name: "Efficiency", cores: @[0],
                                               load: 40, freq: some 1000.0),
                                     CoreGroup(kind: "P", name: "Performance", cores: @[1],
                                               load: 10, freq: none float)],
                           temp: some 45.5)
  result.mem = MemSnapshot(total: 8'u64 shl 30, used: 2'u64 shl 30, available: 6'u64 shl 30)
  result.disks = @[DiskSnapshot(mount: "/", fs: "apfs", total: 1000, used: 400, free: 600)]
  result.net = NetSnapshot(rxTotal: 123456, txTotal: 654321)
  result.gpus = @[GpuSnapshot(name: "G", vendor: "V", util: some 50.0)]
  result.procCount = 42

let text = prometheusText(info, snap(), "9.9.9", 0.25)
let lines = text.splitLines.filterIt(it.len > 0)

proc value(series: string): string =
  for l in lines:
    if l.startsWith(series & " "): return l[series.len + 1 .. ^1]
  "missing: " & series

suite "prometheus text":
  test "every sample follows its HELP and TYPE, each family declared once":
    var declared = initTable[string, string]()
    var current = ""
    for l in lines:
      if l.startsWith("# HELP "):
        current = l.split(' ')[2]
        check current notin declared
      elif l.startsWith("# TYPE "):
        let parts = l.split(' ')
        check parts[2] == current
        check parts[3] in ["gauge", "counter"]
        declared[current] = parts[3]
      else:
        let name = l.split({'{', ' '})[0]
        check name == current
    check declared["loadline_network_receive_bytes_total"] == "counter"

  test "base units and 0-1 ratios":
    check value("loadline_cpu_usage_ratio{mode=\"user\"}") == "0.2"
    check value("loadline_cpu_core_usage_ratio{cpu=\"0\",kind=\"E\"}") == "0.4"
    check value("loadline_cpu_frequency_hertz{group=\"efficiency\"}") == "1000000000"
    check value("loadline_cpu_temperature_celsius") == "45.5"
    check value("loadline_memory_used_bytes") == $(2'u64 shl 30)
    check value("loadline_gpu_usage_ratio{gpu=\"0\",name=\"G\",vendor=\"V\"}") == "0.5"
    check value("loadline_sample_duration_seconds") == "0.25"
    check value("loadline_load_average{period=\"15m\"}") == "0.5"

  test "label values are escaped":
    check "hostname=\"host \\\"one\\\"\"" in text
    check "kernel=\"k\\\\1\"" in text
    check "cpu_model=\"CPU\\nX\"" in text

  test "unknown readings are left out, not reported as zero":
    check "group=\"performance\"" notin text      # that group had no clock reading
    check "loadline_gpu_temperature_celsius" notin text
    var s = snap()
    s.cpu.temp = none float
    s.load = @[]
    let t = prometheusText(info, s, "9.9.9", 0)
    check "loadline_cpu_temperature_celsius" notin t
    check "loadline_load_average" notin t
