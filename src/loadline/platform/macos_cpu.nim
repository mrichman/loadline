## Apple Silicon CPU details, without root:
##
## * core kinds: IODeviceTree:/cpus/<cpu> "cluster-type" ("E"/"P") by
##   "logical-cpu-id"
## * frequency: IOReport's "CPU Core Performance States" residencies, weighted
##   by the DVFS tables in IODeviceTree:/arm-io/pmgr
## * temperature: the IOHID thermal sensors on the CPU die, averaged
##
## IOReport and the IOHIDEventSystemClient calls are private, but they are what
## powermetrics-style tools use and have been stable for years. Every step
## fails soft: Intel Macs get empty results.

when defined(nimony):
  {.feature: "v2".}

import std/[math, strutils]
import ../types
import corefoundation, iokit

{.passL: "-lIOReport".}

{.push importc, cdecl.}
proc IOReportCopyChannelsInGroup(group, subgroup: CFTypeRef; a, b, c: uint64): CFTypeRef
proc IOReportCreateSubscription(a: pointer; channels: CFTypeRef; subscribed: ptr CFTypeRef;
                                b: uint64; c: CFTypeRef): pointer
proc IOReportCreateSamples(subscription: pointer; channels, a: CFTypeRef): CFTypeRef
proc IOReportCreateSamplesDelta(before, after, a: CFTypeRef): CFTypeRef
proc IOReportChannelGetChannelName(channel: CFTypeRef): CFTypeRef
proc IOReportStateGetCount(channel: CFTypeRef): cint
proc IOReportStateGetNameForIndex(channel: CFTypeRef; i: cint): CFTypeRef
proc IOReportStateGetResidency(channel: CFTypeRef; i: cint): int64

proc IOHIDEventSystemClientCreate(alloc: pointer): CFTypeRef
proc IOHIDEventSystemClientSetMatching(client, matching: CFTypeRef): cint
proc IOHIDEventSystemClientCopyServices(client: CFTypeRef): CFTypeRef
proc IOHIDServiceClientCopyProperty(service, key: CFTypeRef): CFTypeRef
proc IOHIDServiceClientCopyEvent(service: CFTypeRef; typ: int64; options: int32;
                                 timestamp: int64): CFTypeRef
proc IOHIDEventGetFloatValue(event: CFTypeRef; field: int32): cdouble
{.pop.}

type
  StateTime* = tuple[name: string; time: int64]
    ## How long a core spent in one performance state.

  Frequency = ref object
    kinds: seq[CoreKind]
    tables: array[CoreKind, seq[float]]   ## MHz of each performance state
    subscription: pointer                 ## nil when IOReport has no such channels
    channels, previous: CF

  Thermal = ref object
    client: CF           ## owns the sensors, so it has to stay
    sensors: seq[CF]

# Thread-local: each thread that samples has its own previous sample.
var
  frequency {.threadvar.}: Frequency
  thermal {.threadvar.}: Thermal

# ------------------------------------------------------------- core kinds

proc number(e: IoEntry; key: string): int =
  ## The device tree keeps integers as little-endian bytes, the registry as
  ## numbers. -1 when absent.
  let v = e[key]
  let b = v.bytes
  if b.len >= 4: int(b[0]) or int(b[1]) shl 8 or int(b[2]) shl 16 or int(b[3]) shl 24
  else: v.integer.int

proc coreKinds*(): seq[CoreKind] =
  let cpus = entryAt("IODeviceTree:/cpus")
  result = @[]
  if cpus.isNil: return
  for cpu in cpus.children("IODeviceTree"):
    let id = cpu.number("logical-cpu-id")
    let kind = case cpu["cluster-type"].str
               of "E": ckEfficiency
               of "P": ckPerformance
               else: ckUnknown
    if id notin 0 ..< 1024 or kind == ckUnknown: continue
    if id >= result.len: result.setLen id + 1
    result[id] = kind

# -------------------------------------------------------------- frequency

proc parseDvfs*(data: openArray[byte]): seq[float] =
  ## MHz of each performance state, from pairs of 32-bit frequency and voltage.
  result = @[]
  for i in countup(0, data.len - 8, 8):
    var f = 0'u32
    for k in 0 .. 3: f = f or data[i + k].uint32 shl (8 * k)
    # M1 to M3 store Hz, M4 and later kHz.
    if f > 0: result.add(if f > 100_000_000: f.float / 1e6 else: f.float / 1e3)

proc activeMHz*(states: openArray[StateTime]; table: openArray[float]): float =
  ## Mean frequency while the core was running, or -1 if it never was. The
  ## first states are the ones where it is off; the rest follow the table.
  var first = 0
  while first < states.len and states[first].name in ["DOWN", "IDLE", "OFF"]: inc first
  var weighted, active = 0.0
  if table.len > 0:
    for i in first ..< states.len:
      weighted += states[i].time.float * table[min(i - first, table.high)]
      active += states[i].time.float
  if active > 0: weighted / active else: -1.0

proc openFrequency(): Frequency =
  result = Frequency(kinds: coreKinds())
  let pmgr = entryAt("IODeviceTree:/arm-io/pmgr")
  if result.kinds.len == 0 or pmgr.isNil: return
  result.tables[ckEfficiency] = parseDvfs(pmgr["voltage-states1-sram"].bytes)
  result.tables[ckPerformance] = parseDvfs(pmgr["voltage-states5-sram"].bytes)
  if result.tables[ckEfficiency].len + result.tables[ckPerformance].len == 0: return
  let (group, subgroup) = (cf"CPU Stats", cf"CPU Core Performance States")
  let found = owned IOReportCopyChannelsInGroup(group.raw, subgroup.raw, 0, 0, 0)
  if found.isNil: return
  let wanted = found.mutableCopy
  var subscribed: CFTypeRef = nil
  result.subscription = IOReportCreateSubscription(nil, wanted.raw, addr subscribed, 0, nil)
  result.channels = owned subscribed

proc states(channel: CF): seq[StateTime] =
  result = @[]
  for i in 0.cint ..< IOReportStateGetCount(channel.raw):
    result.add (borrowed(IOReportStateGetNameForIndex(channel.raw, i)).str,
                IOReportStateGetResidency(channel.raw, i))

proc cpuFreqs*(): seq[float] =
  ## Mean MHz per logical CPU since the previous call on this thread. -1 for
  ## cores that were idle all along, and for every core on the first call.
  ## Empty where it isn't supported.
  result = @[]
  if frequency == nil: frequency = openFrequency()
  let f = frequency
  if f.subscription == nil: return
  let current = owned IOReportCreateSamples(f.subscription, f.channels.raw, nil)
  if current.isNil: return
  result = newSeq[float](f.kinds.len)
  for mhz in result.mitems: mhz = -1

  if not f.previous.isNil:
    # Cores of each kind, in logical CPU order: the order of their channels.
    var cores = default(array[CoreKind, seq[int]])
    let kinds = f.kinds
    for cpu, kind in kinds: cores[kind].add cpu
    var seen = default(array[CoreKind, int])
    let delta = owned IOReportCreateSamplesDelta(f.previous.raw, current.raw, nil)
    for channel in delta["IOReportChannels"]:
      # Per-core channels are "ECPU<cluster><core>0" and "PCPU<cluster><core>0".
      # The shorter names ("ECPU", "PCPU1") are totals for a cluster.
      let name = borrowed(IOReportChannelGetChannelName(channel.raw)).str
      if name.len < 7: continue
      let kind = if name.startsWith("ECPU"): ckEfficiency
                 elif name.startsWith("PCPU"): ckPerformance
                 else: continue
      if seen[kind] < cores[kind].len:
        result[cores[kind][seen[kind]]] = activeMHz(channel.states, f.tables[kind])
      inc seen[kind]
  f.previous = current

# ------------------------------------------------------------ temperature

proc openThermal(): Thermal =
  result = Thermal(client: owned IOHIDEventSystemClientCreate(nil))
  if result.client.isNil: return
  let matching = cfDict({"PrimaryUsagePage": cf(0xff00),   # AppleVendor
                         "PrimaryUsage": cf(5)})           # TemperatureSensor
  discard IOHIDEventSystemClientSetMatching(result.client.raw, matching.raw)
  let product = cf"Product"
  for sensor in owned(IOHIDEventSystemClientCopyServices(result.client.raw)):
    # "PMU tdie<n>" on M1 and later; M1 also has "pACC/eACC MTR Temp Sensor<n>".
    let name = owned(IOHIDServiceClientCopyProperty(sensor.raw, product.raw)).str
    if name.startsWith("PMU tdie") or "ACC MTR Temp" in name: result.sensors.add sensor

proc cpuTemp*(): float =
  ## °C, the mean of the sensors on the CPU die, or -1.
  const temperatureEvent = 15'i32
  if thermal == nil: thermal = openThermal()
  var readings: seq[float] = @[]
  let sensors = thermal.sensors
  for sensor in sensors:
    let event = owned IOHIDServiceClientCopyEvent(sensor.raw, temperatureEvent, 0, 0)
    if event.isNil: continue
    let t = IOHIDEventGetFloatValue(event.raw, temperatureEvent shl 16)
    if t > 0 and t < 150: readings.add t   # some sensors report garbage when gated
  if readings.len > 0: sum(readings) / readings.len.float else: -1.0
