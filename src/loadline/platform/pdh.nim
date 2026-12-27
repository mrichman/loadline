## Windows performance counters (PDH), the numbers behind Task Manager and
## Performance Monitor.
##
##   var q = openQuery(r"\GPU Engine(*)\Utilization Percentage")
##   if q.collect:
##     for (instance, value) in q.values(0): ...

import std/widestrs

type
  # PDH_FMT_COUNTERVALUE_ITEM_W, with the union read as a double.
  Item = object
    name: WideCString
    status: uint32
    value: float64

  Query* = object
    handle: pointer              ## nil when the counters are unavailable
    counters: seq[pointer]       ## nil for each one Windows doesn't have

const
  PDH_FMT_DOUBLE = 0x200'u32
  PDH_FMT_NOCAP100 = 0x8000'u32
  PDH_MORE_DATA = 0x800007D2'u32
  PDH_CSTATUS_NEW_DATA = 1'u32   # 0 is PDH_CSTATUS_VALID_DATA

{.push stdcall, dynlib: "pdh.dll", importc.}
proc PdhOpenQueryW(source: WideCString; userData: uint; query: ptr pointer): uint32
proc PdhAddEnglishCounterW(query: pointer; path: WideCString; userData: uint;
                           counter: ptr pointer): uint32
proc PdhCollectQueryData(query: pointer): uint32
proc PdhGetFormattedCounterArrayW(counter: pointer; format: uint32; size, count: ptr uint32;
                                  items: pointer): uint32
{.pop.}

proc openQuery*(paths: varargs[string]): Query =
  ## Counters by their English names, which work on every display language.
  if PdhOpenQueryW(nil, 0, addr result.handle) != 0:
    result.handle = nil
    return
  for path in paths:
    var counter: pointer
    if PdhAddEnglishCounterW(result.handle, newWideCString(path), 0, addr counter) != 0:
      counter = nil
    result.counters.add counter

proc has*(q: Query; counter: int): bool =
  not q.handle.isNil and not q.counters[counter].isNil

proc collect*(q: Query): bool =
  ## Takes a sample. Rates need two before they have a value.
  not q.handle.isNil and PdhCollectQueryData(q.handle) == 0

proc values*(q: Query; counter: int): seq[tuple[instance: string; value: float]] =
  ## The latest value of each instance (a core, a GPU engine...) that has one.
  if not q.has(counter): return
  const format = PDH_FMT_DOUBLE or PDH_FMT_NOCAP100
  var size, count: uint32
  if PdhGetFormattedCounterArrayW(q.counters[counter], format, addr size, addr count,
                                  nil) != PDH_MORE_DATA:
    return
  # The items come first and the names they point to after them.
  var buf = newSeq[uint64](size.int div 8 + 1)
  if PdhGetFormattedCounterArrayW(q.counters[counter], format, addr size, addr count,
                                  addr buf[0]) != 0:
    return
  let items = cast[ptr UncheckedArray[Item]](addr buf[0])
  for i in 0 ..< count.int:
    if items[i].status <= PDH_CSTATUS_NEW_DATA:
      result.add ($items[i].name, items[i].value)
