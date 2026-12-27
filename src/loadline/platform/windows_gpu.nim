## Windows GPUs for any vendor, using what Task Manager uses:
##
## * DXGI lists the hardware adapters (name, vendor, dedicated VRAM, LUID)
## * the PDH "GPU Engine" counters give utilization per engine (3D, Copy,
##   VideoDecode, ...). An adapter's load is its busiest engine type, which
##   matches Task Manager's "GPU" column.
## * the PDH "GPU Adapter Memory" counters give dedicated and shared usage

import std/[strutils, tables, widestrs]
import ../types
import pdh

type
  Luid* = tuple[high, low: int]
    ## Identifies an adapter until the next restart.

  AdapterDesc = object   # DXGI_ADAPTER_DESC1
    description: array[128, Utf16Char]
    vendorId, deviceId, subSysId, revision: uint32
    dedicatedVideoMemory, dedicatedSystemMemory, sharedSystemMemory: uint
    luidLow: uint32
    luidHigh: int32
    flags: uint32

  # COM objects point to a table of functions, in the order dxgi.h declares them.
  Factory = object       # IDXGIFactory1
    vtable: ptr FactoryTable
  FactoryTable = object
    queryInterface, addRef: pointer
    release: proc (self: ptr Factory): uint32 {.stdcall, gcsafe, raises: [].}
    others: array[9, pointer]
    enumAdapters1: proc (self: ptr Factory; i: uint32; adapter: ptr ptr Adapter): int32 {.stdcall, gcsafe, raises: [].}
  Adapter = object       # IDXGIAdapter1
    vtable: ptr AdapterTable
  AdapterTable = object
    queryInterface, addRef: pointer
    release: proc (self: ptr Adapter): uint32 {.stdcall, gcsafe, raises: [].}
    others: array[7, pointer]
    getDesc1: proc (self: ptr Adapter; desc: ptr AdapterDesc): int32 {.stdcall, gcsafe, raises: [].}

  Guid = object
    a: uint32
    b, c: uint16
    d: array[8, uint8]

const
  IID_IDXGIFactory1 = Guid(a: 0x770aae78'u32, b: 0xf26f, c: 0x4dba,
                           d: [0xa8'u8, 0x29, 0x25, 0x3c, 0x83, 0xd1, 0xb3, 0x87])
  DXGI_ADAPTER_FLAG_SOFTWARE = 2'u32
  maxAdapters = 8
  # Counters, in the order they are opened.
  engine = 0
  dedicated = 1
  shared = 2

proc CreateDXGIFactory1(iid: ptr Guid; factory: ptr ptr Factory): int32 {.
  stdcall, dynlib: "dxgi.dll", importc.}

# Thread-local: rates are measured from this thread's previous call.
var
  counters {.threadvar.}: Query
  opened {.threadvar.}: bool

proc luidOf*(instance: string): Luid =
  ## From a counter instance like
  ## "pid_1234_luid_0x00000000_0x0000C2E1_phys_0_eng_3_engtype_3D".
  result = (-1, -1)
  let parts = instance.split('_')
  let at = parts.find("luid")
  if at >= 0 and at + 2 < parts.len:
    try: result = (cast[int32](fromHex[uint32](parts[at + 1])).int, fromHex[uint32](parts[at + 2]).int)
    except ValueError: discard

proc engineType(instance: string): string =
  let at = instance.find("engtype_")
  if at >= 0: instance[at + len("engtype_") .. ^1] else: ""

proc busiestEngine*(engines: openArray[tuple[instance: string; value: float]];
                    adapter: Luid): float =
  ## Load of an adapter, 0 to 100: every process's use of an engine type added
  ## up, for the type with the most.
  var load: Table[string, float]
  for (instance, value) in engines:
    if luidOf(instance) == adapter: load.mgetOrPut(engineType(instance), 0.0) += value
  for sum in load.values: result = max(result, sum)
  result = min(result, 100.0)

iterator adapters(): AdapterDesc =
  ## Hardware adapters, without Microsoft's software renderers.
  var iid = IID_IDXGIFactory1
  var factory: ptr Factory
  if CreateDXGIFactory1(addr iid, addr factory) >= 0:
    var i = 0'u32
    var adapter: ptr Adapter
    while factory.vtable.enumAdapters1(factory, i, addr adapter) == 0:
      var desc: AdapterDesc
      let ok = adapter.vtable.getDesc1(adapter, addr desc) >= 0
      discard adapter.vtable.release(adapter)
      if ok and (desc.flags and DXGI_ADAPTER_FLAG_SOFTWARE) == 0 and desc.vendorId != 0x1414:
        yield desc
      inc i
    discard factory.vtable.release(factory)

proc vendorName(id: uint32): string =
  case id
  of 0x10de: "NVIDIA"
  of 0x1002, 0x1022: "AMD"
  of 0x8086: "Intel"
  of 0x5143: "Qualcomm"
  else: ""

proc readGpus*(): seq[GpuReading] =
  if not opened:
    opened = true
    counters = openQuery(r"\GPU Engine(*)\Utilization Percentage",
                         r"\GPU Adapter Memory(*)\Dedicated Usage",
                         r"\GPU Adapter Memory(*)\Shared Usage")
    discard counters.collect   # rates need a first sample
  let sampled = counters.has(engine) and counters.collect
  let engines = if sampled: counters.values(engine) else: @[]
  let memory = if sampled: [counters.values(dedicated), counters.values(shared)]
               else: default(array[2, typeof(engines)])

  for desc in adapters():
    if result.len == maxAdapters: continue
    let luid: Luid = (desc.luidHigh.int, desc.luidLow.int)
    var g = GpuReading(name: $cast[WideCString](unsafeAddr desc.description[0]),
                       vendor: vendorName(desc.vendorId), utilization: -1, temperature: -1)
    if engines.len > 0: g.utilization = busiestEngine(engines, luid)
    # Integrated GPUs get at most a small dedicated carve-out and use shared
    # system memory; discrete GPUs report their VRAM as dedicated memory.
    g.unified = desc.dedicatedVideoMemory.uint64 < 512'u64 * 1024 * 1024
    if not g.unified: g.memTotal = desc.dedicatedVideoMemory.uint64
    for i, usage in memory:
      if i == 1 and not g.unified: break
      for (instance, bytes) in usage:
        if luidOf(instance) == luid: g.memUsed += bytes.uint64
    result.add g
