## Prometheus text exposition format (version 0.0.4) for a snapshot.
##
## Names follow Prometheus conventions: base units (`_bytes`, `_seconds`,
## `_hertz`, `_celsius`), shares as 0–1 `_ratio` gauges rather than percent,
## and `_total` counters for the cumulative network bytes, so PromQL's
## `rate()` works on them. Pure code, so it is unit tested.

when defined(nimony):
  {.feature: "v2".}
  import compat

import std/[math, options, sequtils, strutils]
import sysinfo

type Exposition = object
  text: string

proc escapeLabel(v: string): string =
  result = ""
  for c in v:
    case c
    of '\\': result.add "\\\\"
    of '"': result.add "\\\""
    of '\n': result.add "\\n"
    else: result.add c

proc fmtValue(v: float): string =
  if v != v: "NaN"   # Prometheus spelling; Nim's $ gives "nan"
  elif v == Inf: "+Inf"
  elif v == -Inf: "-Inf"
  elif v == v.trunc and abs(v) < 1e15: $int64(v)
  else: $v

proc family(e: var Exposition; name, kind, help: string) =
  e.text.add "# HELP " & name & " " & help & "\n"
  e.text.add "# TYPE " & name & " " & kind & "\n"

proc sample(e: var Exposition; name: string; value: float;
            labels: openArray[(string, string)] = []) =
  e.text.add name
  var first = true
  for (k, v) in labels:
    if v.len == 0: continue   # an empty label value means "no label"
    e.text.add(if first: "{" else: ",")
    e.text.add k & "=\"" & escapeLabel(v) & "\""
    first = false
  if not first: e.text.add "}"
  e.text.add " " & fmtValue(value) & "\n"

proc gauge(e: var Exposition; name, help: string; value: float) =
  e.family(name, "gauge", help)
  e.sample(name, value)

proc scaled[T: SomeNumber](x: Option[T]; by: float): Option[float] =
  if x.isSome: some(x.get.float * by) else: none[float]()

proc gpuFamily(e: var Exposition; name, help: string; gpus: seq[GpuSnapshot];
               values: seq[Option[float]]) =
  ## One sample for each GPU whose value is known.
  if not values.anyIt(it.isSome): return
  e.family(name, "gauge", help)
  for i, g in gpus:
    if values[i].isSome:
      e.sample(name, values[i].get, {"gpu": $i, "name": g.name, "vendor": g.vendor})

proc prometheusText*(info: SystemInfo; s: Snapshot; version: string;
                     sampleSeconds: float): string =
  ## `sampleSeconds`: how long taking the snapshot took (Loadline's own cost).
  var e = Exposition(text: "")

  e.family("loadline_build_info", "gauge", "Loadline version and the Nim version it was built with.")
  e.sample("loadline_build_info", 1, {"version": version, "nim": NimVersion})
  e.family("loadline_system_info", "gauge", "Static facts about this machine.")
  e.sample("loadline_system_info", 1, {"hostname": info.hostname, "os": info.os,
           "kernel": info.kernel, "arch": info.arch, "cpu_model": info.cpuModel})
  e.gauge("loadline_system_uptime_seconds", "Time since the system booted.", s.uptime)
  e.gauge("loadline_sample_duration_seconds",
          "How long Loadline took to read the latest sample.", sampleSeconds)

  # CPU
  e.gauge("loadline_cpu_logical_cores", "Logical CPUs.", info.logicalCores.float)
  e.gauge("loadline_cpu_physical_cores", "Physical CPU cores.", info.physicalCores.float)
  e.family("loadline_cpu_usage_ratio", "gauge",
           "Share of all CPU time by mode over the last interval (0-1).")
  for (mode, v) in [("user", s.cpu.user), ("system", s.cpu.system), ("idle", s.cpu.idle)]:
    e.sample("loadline_cpu_usage_ratio", v / 100, {"mode": mode})
  e.family("loadline_cpu_core_usage_ratio", "gauge",
           "Busy share of each logical CPU over the last interval (0-1).")
  for i, v in s.cpu.cores:
    let kind = if i < info.coreKinds.len: $info.coreKinds[i] else: ""
    e.sample("loadline_cpu_core_usage_ratio", v / 100, {"cpu": $i, "kind": kind})
  if s.cpu.groups.anyIt(it.freq.isSome):
    e.family("loadline_cpu_frequency_hertz", "gauge",
             "Mean clock speed of the cores in each group that ran during the last interval.")
    for g in s.cpu.groups:
      if g.freq.isSome:
        e.sample("loadline_cpu_frequency_hertz", g.freq.get * 1e6,
                 {"group": g.name.toLowerAscii})
  if s.cpu.temp.isSome:
    e.gauge("loadline_cpu_temperature_celsius", "CPU die temperature.", s.cpu.temp.get)
  if s.load.len == 3:
    e.family("loadline_load_average", "gauge", "System load average.")
    for i, period in ["1m", "5m", "15m"]:
      e.sample("loadline_load_average", s.load[i], {"period": period})

  # Memory
  e.gauge("loadline_memory_total_bytes", "Installed memory.", s.mem.total.float)
  e.gauge("loadline_memory_used_bytes", "Memory in use.", s.mem.used.float)
  e.gauge("loadline_memory_available_bytes", "Memory available to programs.", s.mem.available.float)
  e.gauge("loadline_swap_total_bytes", "Swap space.", s.mem.swapTotal.float)
  e.gauge("loadline_swap_used_bytes", "Swap in use.", s.mem.swapUsed.float)

  # Storage
  for (name, help) in [("size", "Size of each volume."), ("used", "Space used on each volume."),
                       ("free", "Free space on each volume.")]:
    let metric = "loadline_filesystem_" & name & "_bytes"
    e.family(metric, "gauge", help)
    for d in s.disks:
      let v = case name
              of "size": d.total
              of "used": d.used
              else: d.free
      e.sample(metric, v.float, {"mountpoint": d.mount, "fstype": d.fs})

  # Network
  e.family("loadline_network_receive_bytes_total", "counter",
           "Bytes received on physical interfaces since boot.")
  e.sample("loadline_network_receive_bytes_total", s.net.rxTotal.float)
  e.family("loadline_network_transmit_bytes_total", "counter",
           "Bytes sent on physical interfaces since boot.")
  e.sample("loadline_network_transmit_bytes_total", s.net.txTotal.float)

  # GPUs
  e.gpuFamily("loadline_gpu_usage_ratio", "GPU busy share over the last interval (0-1).",
              s.gpus, s.gpus.mapIt(scaled(it.util, 0.01)))
  e.gpuFamily("loadline_gpu_memory_used_bytes",
              "GPU memory in use: VRAM, or the GPU's share of unified memory.",
              s.gpus, s.gpus.mapIt(scaled(it.memUsed, 1.0)))
  e.gpuFamily("loadline_gpu_memory_total_bytes", "Dedicated GPU memory.",
              s.gpus, s.gpus.mapIt(scaled(it.memTotal, 1.0)))
  e.gpuFamily("loadline_gpu_temperature_celsius", "GPU temperature.",
              s.gpus, s.gpus.mapIt(scaled(it.temp, 1.0)))

  e.gauge("loadline_processes", "Processes running.", s.procCount.float)
  e.text
