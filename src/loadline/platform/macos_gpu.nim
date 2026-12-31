## macOS GPUs via IOKit: every graphics driver publishes an `IOAccelerator`
## service whose "PerformanceStatistics" dictionary carries live utilization
## and memory figures. No root or private frameworks are needed: Activity
## Monitor's GPU History reads the same data.
##
## * Apple Silicon (AGXAccelerator): "model", "gpu-core-count", and
##   "In use system memory" (unified memory)
## * Intel Macs (AMD/Intel drivers): "vramUsedBytes", plus "VRAM,totalMB" on
##   the accelerator or its PCI parent

when defined(nimony):
  {.feature: "v2".}

import std/strutils
import ../types
import corefoundation, iokit

proc readGpus*(): seq[GpuReading] =
  result = @[]
  for acc in services("IOAccelerator"):
    let parent = acc.parent
    var g = GpuReading(utilization: -1, temperature: -1)
    g.name = acc["model"].str
    if g.name.len == 0 and not parent.isNil: g.name = parent["model"].str
    let cores = acc["gpu-core-count"].integer
    g.cores = max(cores, 0).int
    # Apple's own GPUs (AGX) share the SoC's memory with the CPU.
    g.unified = cores > 0 or g.name.len >= 5 and g.name[0 ..< 5] == "Apple"
    g.vendor =
      if g.unified: "Apple"
      elif g.name.len >= 3 and g.name[0 ..< 3] in ["AMD", "ATI"]: "AMD"
      elif g.name.len >= 5 and g.name[0 ..< 5] == "Intel": "Intel"
      elif g.name.len >= 6 and g.name[0 ..< 6] == "NVIDIA": "NVIDIA"
      else: ""
    if g.name.len == 0: g.name = "GPU"
    # Apple Silicon reports the SoC name ("Apple M4 Pro"), the same as the
    # CPU model, so say which part of the chip this is.
    elif g.unified and not g.name.endsWith("GPU"): g.name &= " GPU"

    var vramMB = acc["VRAM,totalMB"].integer
    if vramMB < 0 and not parent.isNil: vramMB = parent["VRAM,totalMB"].integer
    if vramMB > 0 and not g.unified: g.memTotal = vramMB.uint64 * 1024 * 1024

    let stats = acc["PerformanceStatistics"]
    let util = stats["Device Utilization %"].integer
    if util >= 0: g.utilization = min(util.float, 100.0)
    let inUse = stats["In use system memory"].integer    # Apple Silicon
    let vramUsed = stats["vramUsedBytes"].integer         # discrete GPUs
    if inUse > 0: g.memUsed = inUse.uint64
    elif vramUsed > 0: g.memUsed = vramUsed.uint64
    result.add g
