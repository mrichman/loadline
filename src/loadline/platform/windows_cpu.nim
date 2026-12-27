## Windows CPU details: core kinds and current frequency.
##
## * kinds: `GetLogicalProcessorInformationEx` gives every core an
##   EfficiencyClass; on hybrid CPUs (Intel 12th gen+, Snapdragon X) the lowest
##   class is the efficiency cores
## * frequency: base clock (`CallNtPowerInformation`) × the PDH counter
##   "% Processor Performance", which is how Task Manager computes "Speed"
##
## Windows has no unprivileged CPU temperature API, so temperature stays unknown.

import std/[strutils, widestrs]
import ../types
import pdh

type
  PowerInfo = object   # PROCESSOR_POWER_INFORMATION, documented but in no SDK header
    number, maxMhz, currentMhz, mhzLimit, maxIdleState, currentIdleState: uint32

  Clock = ref object
    baseMhz: seq[float]
    performance: Query

const
  RelationProcessorCore = 0'i32
  ProcessorInformation = 11'i32

{.push stdcall, importc.}
proc GetActiveProcessorCount(group: uint16): uint32 {.dynlib: "kernel32".}
proc GetLogicalProcessorInformationEx(relation: int32; buf: pointer;
                                      len: ptr uint32): int32 {.dynlib: "kernel32".}
proc CallNtPowerInformation(level: int32; input: pointer; inputLen: uint32;
                            output: pointer; outputLen: uint32): int32 {.dynlib: "powrprof".}
{.pop.}

# Thread-local: rates are measured from this thread's previous call.
var clock {.threadvar.}: Clock

proc parseCoreKinds*(data: openArray[byte]): seq[CoreKind] =
  ## From SYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX records, one per core: the
  ## kind of each logical CPU in group 0. Empty when all cores are alike.
  # Offsets into a record: Size 4, EfficiencyClass 9, GroupMask 32 (an
  # affinity mask as wide as a pointer, then the group number).
  const
    maskAt = 32
    groupAt = maskAt + sizeof(uint)
  proc read[T](data: openArray[byte]; at: int): T =
    copyMem(addr result, unsafeAddr data[at], sizeof(T))   # `at` may not be aligned
  var classes: seq[int]      # by logical CPU, -1 for gaps
  var at = 0
  while at + groupAt + 2 <= data.len:
    let size = read[uint32](data, at + 4).int
    if size == 0: break
    if read[uint16](data, at + groupAt) == 0:
      let mask = read[uint](data, at + maskAt)
      for cpu in 0 ..< 8 * sizeof(uint):
        if (mask and (1'u shl cpu)) != 0:
          while classes.len <= cpu: classes.add -1
          classes[cpu] = data[at + 9].int
    at += size
  if classes.len == 0: return
  var lowest = 255
  for c in classes:
    if c >= 0: lowest = min(lowest, c)
  if max(classes) == lowest: return
  for c in classes:
    result.add(if c < 0: ckUnknown elif c == lowest: ckEfficiency else: ckPerformance)

proc coreKinds*(): seq[CoreKind] =
  var len: uint32
  discard GetLogicalProcessorInformationEx(RelationProcessorCore, nil, addr len)
  if len == 0: return
  var buf = newSeq[byte](len.int)
  if GetLogicalProcessorInformationEx(RelationProcessorCore, addr buf[0], addr len) != 0:
    result = parseCoreKinds(buf.toOpenArray(0, len.int - 1))

proc cpuOf*(instance: string): int =
  ## The logical CPU of a counter instance "<group>,<cpu>" in group 0, or -1
  ## for other groups and the totals ("_Total", "0,_Total").
  result = -1
  if instance.startsWith("0,"):
    try: result = parseInt(instance[2 .. ^1])
    except ValueError: discard

proc openClock(): Clock =
  result = Clock(performance: openQuery(r"\Processor Information(*)\% Processor Performance"))
  var info = newSeq[PowerInfo](max(GetActiveProcessorCount(0).int, 1))
  if CallNtPowerInformation(ProcessorInformation, nil, 0, addr info[0],
                            uint32(info.len * sizeof(PowerInfo))) == 0:
    for cpu in info: result.baseMhz.add cpu.maxMhz.float

proc cpuFreqs*(): seq[float] =
  ## MHz per logical CPU, -1 where unknown. Empty until the counter has two
  ## samples, or when Windows doesn't have it.
  if clock.isNil: clock = openClock()
  if not clock.performance.collect: return
  for (instance, percent) in clock.performance.values(0):
    let cpu = cpuOf(instance)
    if cpu notin 0 .. clock.baseMhz.high or clock.baseMhz[cpu] == 0: continue
    while result.len <= cpu: result.add -1
    result[cpu] = clock.baseMhz[cpu] * percent / 100
