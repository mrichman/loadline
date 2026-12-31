## The drive that holds the startup volume, and free space as Finder counts it:
##
## * bytes read and written since boot: "Statistics" of the drive's
##   IOBlockStorageDriver, found by walking up the IORegistry from the volume
## * temperature and wear: the NVMe SMART log, through IOKit's public
##   NVMeSMARTLib plug-in. No root needed. SATA drives and virtual machines
##   don't have it
##
## The slower lookups are cached for a few seconds.

when defined(nimony):
  {.feature: "v2".}

import std/[monotimes, options, strutils, tables, times]
import ../types
import ../compat
import corefoundation, iokit

const
  plugInHeader = "<IOKit/IOCFPlugIn.h>"
  smartHeader = "<IOKit/storage/nvme/NVMeSMARTLibExternal.h>"
  cacheFor = initDuration(seconds = 10)

type
  Statfs {.importc: "struct statfs", header: "<sys/mount.h>".} = object
    f_mntfromname: array[1024, char]

  # IOKit plug-ins are COM-style: a pointer to a pointer to a table of functions.
  UuidBytes {.importc: "CFUUIDBytes", header: plugInHeader.} = object
  PlugIn {.importc: "IOCFPlugInInterface", header: plugInHeader.} = object
    QueryInterface: proc (self: pointer; id: UuidBytes; found: ptr pointer): int32 {.cdecl, gcsafe, raises: [].}
  SmartData {.importc: "NVMeSMARTData", header: smartHeader.} = object
    TEMPERATURE: uint16        # kelvins
    PERCENTAGE_USED: uint8     # of the rated endurance; can pass 100
  SmartPlugIn {.importc: "IONVMeSMARTInterface", header: smartHeader.} = object
    SMARTReadData: proc (self: pointer; data: ptr SmartData): cint {.cdecl, gcsafe, raises: [].}
    Release: proc (self: pointer): uint32 {.cdecl, gcsafe, raises: [].}

  Drive = ref object
    driver, smart: IoEntry     ## nil when there is none
  Smart = tuple[tempC, health: float]

var
  kIONVMeSMARTUserClientTypeID {.importc, header: smartHeader.}: CFTypeRef
  kIONVMeSMARTInterfaceID {.importc, header: smartHeader.}: CFTypeRef
  kIOCFPlugInInterfaceID {.importc, header: plugInHeader.}: CFTypeRef
  importantUsageKey {.importc: "kCFURLVolumeAvailableCapacityForImportantUsageKey",
                      header: "<CoreFoundation/CoreFoundation.h>".}: CFTypeRef

proc statfs(path: cstring; buf: ptr Statfs): cint {.importc, header: "<sys/mount.h>".}
{.push importc, header: "<CoreFoundation/CoreFoundation.h>".}
proc CFUUIDGetUUIDBytes(id: CFTypeRef): UuidBytes
proc CFURLCreateFromFileSystemRepresentation(alloc: pointer; path: cstring; len: clong;
                                             isDir: bool): CFTypeRef
proc CFURLCopyResourcePropertyForKey(url, key: CFTypeRef; value: ptr CFTypeRef;
                                     error: pointer): bool
{.pop.}
{.push importc, header: plugInHeader.}
proc IOCreatePlugInInterfaceForService(service: IoHandle; plugInType, interfaceType: CFTypeRef;
                                       plugIn: ptr ptr ptr PlugIn; score: ptr int32): cint
proc IODestroyPlugInInterface(plugIn: ptr ptr PlugIn): cint
{.pop.}

# Thread-local: the sampler thread owns its own.
var
  drive {.threadvar.}: Drive
  smartAt {.threadvar.}: Option[MonoTime]
  smart {.threadvar.}: Smart
  purgeable {.threadvar.}: Table[string, (MonoTime, uint64)]

proc findDrive(): Drive =
  result = Drive()
  var fs {.noinit.}: Statfs
  if statfs("/", addr fs) != 0: return
  let device = textAt(addr fs.f_mntfromname[0])
  if not device.startsWith("/dev/"): return
  var e = volumeEntry(device[5 .. ^1])
  while not e.isNil and result.smart.isNil:
    if result.driver.isNil and e.conformsTo("IOBlockStorageDriver"): result.driver = e
    if not e["NVMe SMART Capable"].isNil: result.smart = e
    e = e.parent

proc readSmart(service: IoEntry): Smart =
  result = (-1.0, -1.0)
  if service.isNil: return
  var
    plugIn: ptr ptr PlugIn = nil
    score = 0'i32
  if IOCreatePlugInInterfaceForService(service.handle, kIONVMeSMARTUserClientTypeID,
      kIOCFPlugInInterfaceID, addr plugIn, addr score) != 0 or plugIn == nil:
    return
  defer: discard IODestroyPlugInInterface(plugIn)
  var found: pointer = nil
  discard plugIn[].QueryInterface(plugIn, CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID), addr found)
  if found == nil: return
  let log = cast[ptr ptr SmartPlugIn](found)
  defer: discard log[].Release(log)
  var data {.noinit.}: SmartData
  if log[].SMARTReadData(log, addr data) == 0 and data.TEMPERATURE > 0:
    result = (data.TEMPERATURE.float - 273.15, max(0.0, 100 - data.PERCENTAGE_USED.float))

proc readDrive*(): Option[DriveReading] =
  result = none[DriveReading]()
  if drive == nil: drive = findDrive()
  if drive.driver.isNil: return
  let stats = drive.driver["Statistics"]
  if not stats.isDict: return
  let now = getMonoTime()
  if smartAt.isNone or now - smartAt.get > cacheFor:
    smart = readSmart(drive.smart)
    smartAt = some now
  result = some DriveReading(readBytes: max(0, stats["Bytes (Read)"].integer).uint64,
                             writtenBytes: max(0, stats["Bytes (Write)"].integer).uint64,
                             tempC: smart.tempC, health: smart.health)

proc finderAvailable(mount: string): uint64 =
  ## Free space with what macOS would purge on demand (caches, local
  ## snapshots) counted as free; 0 when the volume doesn't say. Asks another
  ## process, so not for every sample.
  result = 0
  var path = mount
  let url = owned CFURLCreateFromFileSystemRepresentation(nil, path.toCString, mount.len.clong, true)
  if url.isNil: return
  var value: CFTypeRef = nil
  if CFURLCopyResourcePropertyForKey(url.raw, importantUsageKey, addr value, nil):
    result = max(0, owned(value).integer).uint64

proc freeSpace*(mount: string; unused: uint64): uint64 =
  ## `unused` (what statfs calls available) plus what macOS would purge.
  let now = getMonoTime()
  var (checkedAt, extra) = purgeable.getOrDefault(mount)
  if mount notin purgeable or now - checkedAt > cacheFor:
    let avail = finderAvailable(mount)
    extra = if avail > unused: avail - unused else: 0'u64
    purgeable[mount] = (now, extra)
  unused + extra
