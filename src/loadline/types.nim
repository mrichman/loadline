## Raw, platform-independent readings produced by the per-OS backends.
## Each backend fills these with cumulative counters; `sysinfo.nim` turns
## consecutive readings into rates and percentages.

import std/options

type
  StaticInfo* = object
    hostname*: string
    osName*: string        ## e.g. "macOS 15.6", "Ubuntu 24.04.1 LTS", "Windows 11"
    kernel*: string        ## e.g. "Darwin 24.6.0", "Linux 6.8.0", "NT 10.0.26100"
    arch*: string
    cpuModel*: string
    logicalCores*: int
    physicalCores*: int
    totalMemory*: uint64
    coreKinds*: seq[CoreKind]   ## per logical CPU; empty when all cores are alike

  CpuTicks* = object
    ## Cumulative CPU time in arbitrary but consistent units.
    ## user includes nice; system includes interrupt time; idle includes iowait.
    user*, system*, idle*: uint64

  CoreKind* = enum
    ## Hybrid CPUs (Apple Silicon, Intel 12th gen+, ARM big.LITTLE) mix core types.
    ckUnknown = "", ckEfficiency = "E", ckPerformance = "P"

  MemSplit* = object
    ## What "used" is made of, as Activity Monitor breaks it down (macOS).
    app*, wired*, compressed*: uint64
    pressure*: float       ## 0..100, how short of memory the system is
    level*: string         ## "Normal", "Warning" or "Critical"

  MemReading* = object
    total*, used*, available*: uint64
    swapTotal*, swapUsed*: uint64
    split*: Option[MemSplit]

  DiskReading* = object
    mount*, fsType*: string
    total*, free*: uint64

  DriveReading* = object
    ## The drive with the startup volume (macOS).
    readBytes*, writtenBytes*: uint64   ## cumulative since boot
    tempC*: float          ## -1 when unknown
    health*: float         ## % of the rated endurance left, -1 when unknown

  NetReading* = object
    ## Cumulative byte counters over all physical, non-loopback interfaces.
    rxBytes*, txBytes*: uint64

  NetProc* = object
    pid*: int
    name*: string
    rxTotal*, txTotal*: uint64
    rxRate*, txRate*: float   ## bytes/s

  PublicIp* = object
    address*, country*: string   ## country: "US", or "" when unknown

  NetInfo* = object
    ## For the Network panel (macOS), gathered by netinfo.nim.
    checks*: seq[float]       ## latency in ms, -1 for no answer; oldest first
    bsdName*, interfaceName*, mac*, localIp*: string
    up*: bool
    publicIps*: seq[PublicIp]
    publicChecked*: bool      ## false while the first lookup is running
    procs*: seq[NetProc]      ## busiest first

  GpuReading* = object
    ## One graphics adapter. Unlike CPU time, GPU APIs report utilization
    ## as an instantaneous percentage, so no previous sample is needed.
    name*: string          ## e.g. "Apple M4 Pro", "NVIDIA GeForce RTX 4070"
    vendor*: string        ## "Apple", "NVIDIA", "AMD", "Intel", ...
    utilization*: float    ## 0..100, or -1 when the driver doesn't report it
    memUsed*: uint64       ## bytes in use by the GPU (0 when unknown)
    memTotal*: uint64      ## dedicated VRAM; 0 for unified/shared memory or unknown
    unified*: bool         ## memory is shared with the CPU (Apple Silicon, most iGPUs)
    temperature*: float    ## °C, or -1 when unknown
    cores*: int            ## GPU core count where the OS reports it (Apple), else 0

  ProcReading* = object
    pid*, ppid*: int       ## ppid: parent process, 0 when none or unknown
    name*: string
    cpuSeconds*: float     ## cumulative user + system CPU time
    rssBytes*: uint64
    footprintBytes*: uint64   ## macOS: Activity Monitor's "Memory"; 0 elsewhere
    ioKnown*: bool         ## the OS let us read the I/O counters below
    readBytes*, writeBytes*: uint64   ## cumulative storage I/O

  Reading* = object
    ## One sample of everything that changes over time.
    cpuTotal*: CpuTicks
    cpuCores*: seq[CpuTicks]
    cpuFreqMHz*: seq[float]   ## per logical CPU, -1 = unknown/idle; empty if unsupported
    cpuTempC*: float          ## CPU/SoC temperature, -1 when unknown
    mem*: MemReading
    disks*: seq[DiskReading]
    drive*: Option[DriveReading]
    net*: NetReading
    gpus*: seq[GpuReading]   ## empty when the machine has no (supported) GPU
    procs*: seq[ProcReading]
    procCount*: int        ## every process on the system, readable or not
    uptimeSec*: float
    loadAvg*: seq[float]   ## empty where the OS has no load average (Windows)
