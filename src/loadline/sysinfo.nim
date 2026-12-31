## Cross-platform system sampler.
##
## Each OS backend returns cumulative counters (`Reading`). A `Sampler` keeps
## the previous reading so it can report rates: CPU %, network bytes/s and
## per-process CPU %. The results are plain Nim objects (`Snapshot`,
## `SystemInfo`); the bridge turns them into JSON and TypeScript types for the
## UI, so the field names here are the names the page sees.

when defined(nimony):
  {.feature: "v2".}
  import compat

import std/[algorithm, monotimes, options, sequtils, strutils, tables, times]
import types
export types, options

when defined(macosx):
  import platform/macos as backend
elif defined(linux):
  import platform/linux as backend
elif defined(windows):
  import platform/windows as backend
else:
  {.error: "No system-info backend for this OS".}

type
  SystemInfo* = object
    ## What doesn't change while the app runs.
    hostname*, os*, kernel*, arch*, cpuModel*: string
    logicalCores*, physicalCores*: int
    totalMemory*: uint64
    coreKinds*: string          ## one "E"/"P" per logical CPU; "" when all are alike

  CoreGroup* = object
    ## Cores of one kind (a "cluster" on Apple Silicon), or all cores.
    kind*: string               ## "E", "P" or "" for a CPU without core types
    name*: string               ## "Efficiency", "Performance" or "Cores"
    cores*: seq[int]            ## logical CPU indexes
    load*: float                ## mean load, %
    freq*: Option[float]        ## mean MHz of the cores that ran

  CpuSnapshot* = object
    total*, user*, system*, idle*: float   ## %, user + system = total
    cores*: seq[float]                     ## load per logical CPU, %
    groups*: seq[CoreGroup]
    freq*: seq[Option[float]]              ## MHz per logical CPU; empty if unsupported
    freqAvg*: Option[float]
    temp*: Option[float]                   ## °C

  MemSnapshot* = object
    total*, used*, available*, swapTotal*, swapUsed*: uint64
    split*: Option[MemSplit]    ## macOS only

  DiskSnapshot* = object
    mount*, fs*: string
    total*, used*, free*: uint64

  DriveSnapshot* = object
    ## The drive with the startup volume.
    readRate*, writeRate*: float      ## bytes/s
    readTotal*, writeTotal*: uint64   ## since boot
    temp*: Option[float]              ## °C
    health*: Option[float]            ## % of the rated endurance left

  NetSnapshot* = object
    rxRate*, txRate*: float     ## bytes/s
    rxTotal*, txTotal*: uint64

  GpuSnapshot* = object
    name*, vendor*: string
    unified*: bool              ## shares system memory (Apple Silicon, most iGPUs)
    cores*: int                 ## 0 when unknown
    util*: Option[float]        ## %, none when the driver doesn't say
    memUsed*, memTotal*: Option[uint64]
    temp*: Option[float]        ## °C

  ProcSnapshot* = object
    pid*: int
    ppid*: int                  ## parent process; 0 when none or unknown
    name*: string
    cpu*: float                 ## % of one core, like `top`
    mem*: uint64                ## resident bytes
    footprint*: uint64          ## macOS: Activity Monitor's "Memory"; 0 when unknown
    diskRead*, diskWrite*: Option[float]   ## bytes/s; none when the OS won't say

  Snapshot* = object
    time*: float                ## ms since the Unix epoch
    uptime*: float              ## seconds
    load*: seq[float]           ## 1, 5, 15 min; empty on Windows
    cpu*: CpuSnapshot
    mem*: MemSnapshot
    disks*: seq[DiskSnapshot]
    drive*: Option[DriveSnapshot]   ## macOS only
    net*: NetSnapshot
    gpus*: seq[GpuSnapshot]
    procs*: seq[ProcSnapshot]   ## busiest first
    procCount*: int             ## every process, readable or not
    procVisible*: int           ## processes this user can read

  Sampler* = object
    prev: Reading
    prevAt: MonoTime
    prevProcCpu: Table[int, float]   # pid -> cumulative CPU seconds
    prevProcIo: Table[int, (uint64, uint64)]   # pid -> cumulative bytes read, written
    primed: bool
    kinds: seq[CoreKind]             # cached from staticInfo on the first sample
    kindsRead: bool

proc staticInfo*(): StaticInfo = backend.staticInfo()

proc readSystemInfo*(): SystemInfo =
  let s = backend.staticInfo()
  SystemInfo(hostname: s.hostname, os: s.osName, kernel: s.kernel, arch: s.arch,
             cpuModel: s.cpuModel, logicalCores: s.logicalCores,
             physicalCores: s.physicalCores, totalMemory: s.totalMemory,
             coreKinds: s.coreKinds.mapIt($it).join)

type CpuSplit = tuple[busy, user, system, idle: float]   # percentages

proc split(cur, prev: CpuTicks): CpuSplit =
  template d(f: untyped): float = (cur.f - min(prev.f, cur.f)).float
  let (u, s, i) = (d(user), d(system), d(idle))
  let total = u + s + i
  if total <= 0: return (0.0, 0.0, 0.0, 100.0)
  (clamp((u + s) / total * 100, 0.0, 100.0), u / total * 100, s / total * 100, i / total * 100)

proc pct(cur, prev: CpuTicks): float = split(cur, prev).busy

proc kindName(k: CoreKind): string =
  case k
  of ckEfficiency: "Efficiency"
  of ckPerformance: "Performance"
  of ckUnknown: "Cores"

proc mean(xs: openArray[float]): float =
  result = 0.0
  for x in xs: result += x
  if xs.len > 0: result /= xs.len.float

proc activeMean(mhz: openArray[float]): Option[float] =
  ## Mean of the cores that ran during the interval; none if none did.
  let active = mhz.filterIt(it > 0)
  if active.len > 0: some(mean(active)) else: none[float]()

proc known[T: SomeNumber](x: T): Option[T] =
  ## Backends report "unknown" as a negative number (or 0 for sizes).
  if x > T(0): some(x) else: none[T]()

proc rate(cur, prev: uint64; secs: float): float =
  # Counters can reset (interface removed, sleep/wake); never report negative rates.
  if cur < prev or secs <= 0: 0.0 else: (cur - prev).float / secs

proc cpuSnapshot(s: Sampler; cur: Reading): CpuSnapshot =
  let n = cur.cpuCores.len
  result = CpuSnapshot()
  result.cores = newSeq[float](n)
  for i, c in cur.cpuCores:
    result.cores[i] = if s.primed and i < s.prev.cpuCores.len: pct(c, s.prev.cpuCores[i]) else: 0.0
  let t = if s.primed: split(cur.cpuTotal, s.prev.cpuTotal) else: (0.0, 0.0, 0.0, 100.0)
  (result.total, result.user, result.system, result.idle) = t
  result.freq = cur.cpuFreqMHz.mapIt(known(it))
  result.freqAvg = activeMean(cur.cpuFreqMHz)
  result.temp = known(cur.cpuTempC)

  # Core groups ("clusters"): one per core kind on hybrid CPUs, in the order
  # the OS numbers them (Apple: E first; Intel: P first), else a single group.
  let kinds = if s.kinds.len == n: s.kinds else: newSeq[CoreKind](n)
  var order: seq[CoreKind] = @[]
  for k in kinds:
    if k notin order: order.add k
  for k in order:
    var g = CoreGroup(kind: $k, name: kindName(k))
    var loads, mhz: seq[float] = @[]
    for i in 0 ..< n:
      if kinds[i] != k: continue
      g.cores.add i
      loads.add result.cores[i]
      if i < cur.cpuFreqMHz.len: mhz.add cur.cpuFreqMHz[i]
    g.load = mean(loads)
    g.freq = activeMean(mhz)
    result.groups.add g

proc busiestFirst(a, b: ProcSnapshot): int =
  result = cmp(b.cpu, a.cpu)
  if result == 0: result = cmp(b.mem, a.mem)

proc sample*(s: var Sampler; topN = 60): Snapshot =
  ## Takes a reading and returns a snapshot for the UI. The first call has no
  ## previous reading, so its rates are zero.
  let now = getMonoTime()
  let cur = backend.reading()
  let secs = if s.primed: (now - s.prevAt).inNanoseconds.float / 1e9 else: 0.0
  if not s.kindsRead:
    s.kinds = backend.staticInfo().coreKinds
    s.kindsRead = true

  result = Snapshot()
  result.time = epochTime() * 1000
  result.uptime = cur.uptimeSec
  result.load = cur.loadAvg
  result.cpu = s.cpuSnapshot(cur)
  result.mem = MemSnapshot(total: cur.mem.total, used: cur.mem.used,
                           available: cur.mem.available,
                           swapTotal: cur.mem.swapTotal, swapUsed: cur.mem.swapUsed,
                           split: cur.mem.split)
  for d in cur.disks:
    result.disks.add DiskSnapshot(mount: d.mount, fs: d.fsType, total: d.total,
                                  used: d.total - min(d.free, d.total), free: d.free)
  if cur.drive.isSome:
    let d = cur.drive.get
    var x = DriveSnapshot(readTotal: d.readBytes, writeTotal: d.writtenBytes, temp: known(d.tempC),
                          health: (if d.health >= 0: some(d.health) else: none[float]()))
    if s.prev.drive.isSome:
      x.readRate = rate(d.readBytes, s.prev.drive.get.readBytes, secs)
      x.writeRate = rate(d.writtenBytes, s.prev.drive.get.writtenBytes, secs)
    result.drive = some x
  result.net = NetSnapshot(rxRate: rate(cur.net.rxBytes, s.prev.net.rxBytes, secs),
                           txRate: rate(cur.net.txBytes, s.prev.net.txBytes, secs),
                           rxTotal: cur.net.rxBytes, txTotal: cur.net.txBytes)
  for g in cur.gpus:
    result.gpus.add GpuSnapshot(name: g.name, vendor: g.vendor, unified: g.unified,
                                cores: g.cores,
                                util: (if g.utilization >= 0: some(g.utilization) else: none[float]()),
                                memUsed: known(g.memUsed), memTotal: known(g.memTotal),
                                temp: known(g.temperature))

  # Per-process CPU % is relative to one core (like `top`): 200% = two cores.
  var procCpu = initTable[int, float](cur.procs.len)
  var procIo = initTable[int, (uint64, uint64)](cur.procs.len)
  var procs = newSeq[ProcSnapshot](cur.procs.len)
  for i, p in cur.procs:
    procCpu[p.pid] = p.cpuSeconds
    var cpu = 0.0
    if secs > 0 and p.pid in s.prevProcCpu:
      cpu = max(0.0, p.cpuSeconds - s.prevProcCpu.getOrDefault(p.pid)) / secs * 100
    procs[i] = ProcSnapshot(pid: p.pid, ppid: p.ppid, name: p.name, cpu: cpu, mem: p.rssBytes,
                            footprint: p.footprintBytes)
    if p.ioKnown:
      procIo[p.pid] = (p.readBytes, p.writeBytes)
      if secs > 0 and p.pid in s.prevProcIo:
        let (r0, w0) = s.prevProcIo.getOrDefault(p.pid)
        procs[i].diskRead = some rate(p.readBytes, r0, secs)
        procs[i].diskWrite = some rate(p.writeBytes, w0, secs)
  procs.sort(busiestFirst)
  result.procs = procs[0 ..< min(topN, procs.len)]
  result.procCount = cur.procCount
  result.procVisible = cur.procs.len

  s.prev = cur
  s.prevAt = now
  s.prevProcCpu = procCpu
  s.prevProcIo = procIo
  s.primed = true
