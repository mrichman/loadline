## Startup drive activity, temperature and wear, and free space as Finder
## counts it; see `c/macos_disk.c` for the data sources. The slower lookups are
## cached for a few seconds.

import std/[monotimes, options, tables, times]
import ../types

{.compile: "c/macos_disk.c".}
{.passL: "-framework IOKit -framework CoreFoundation".}

proc ll_drive_io(bytesRead, bytesWritten: ptr uint64): cint {.importc, cdecl.}
proc ll_drive_smart(temp, used: ptr cdouble): cint {.importc, cdecl.}
proc ll_volume_available(mount: cstring): uint64 {.importc, cdecl.}

const cacheFor = initDuration(seconds = 10)

type Smart = tuple[tempC, health: float]

# Thread-local: the sampler thread owns its own.
var
  smartAt {.threadvar.}: Option[MonoTime]
  smart {.threadvar.}: Smart
  purgeable {.threadvar.}: Table[string, (MonoTime, uint64)]

proc readDrive*(): Option[DriveReading] =
  var d: DriveReading
  if ll_drive_io(addr d.readBytes, addr d.writtenBytes) == 0: return
  let now = getMonoTime()
  if smartAt.isNone or now - smartAt.get > cacheFor:
    var temp, used: cdouble
    smart = if ll_drive_smart(addr temp, addr used) != 0: (temp.float, max(0.0, 100 - used))
            else: (-1.0, -1.0)
    smartAt = some now
  (d.tempC, d.health) = smart
  some d

proc freeSpace*(mount: string; unused: uint64): uint64 =
  ## `unused` (what statfs calls available) plus what macOS would purge.
  let now = getMonoTime()
  if mount notin purgeable or now - purgeable[mount][0] > cacheFor:
    let avail = ll_volume_available(mount.cstring)
    purgeable[mount] = (now, if avail > unused: avail - unused else: 0'u64)
  unused + purgeable[mount][1]
