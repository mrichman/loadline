## Reading macOS's IORegistry, the tree of devices and drivers. Like `CF`, an
## `IoEntry` holds a reference that Nim's destructors look after.

when defined(nimony):
  {.feature: "v2".}

import ../compat
import corefoundation

{.passL: "-framework IOKit".}

type
  IoHandle* = cuint            ## io_object_t; 0 is "none"
  IoEntry* = object
    handle: IoHandle

{.push importc, header: "<IOKit/IOKitLib.h>".}
proc IOObjectRetain(obj: IoHandle): cint
proc IOObjectRelease(obj: IoHandle): cint
proc IOObjectConformsTo(obj: IoHandle; class: cstring): cuint
proc IOIteratorNext(iter: IoHandle): IoHandle
proc IOServiceMatching(name: cstring): CFTypeRef
proc IOBSDNameMatching(mainPort, options: cuint; name: cstring): CFTypeRef
proc IOServiceGetMatchingService(mainPort: cuint; matching: CFTypeRef): IoHandle
proc IOServiceGetMatchingServices(mainPort: cuint; matching: CFTypeRef;
                                  iter: ptr IoHandle): cint
proc IORegistryEntryFromPath(mainPort: cuint; path: cstring): IoHandle
proc IORegistryEntryGetParentEntry(entry: IoHandle; plane: cstring; parent: ptr IoHandle): cint
proc IORegistryEntryGetChildIterator(entry: IoHandle; plane: cstring; iter: ptr IoHandle): cint
proc IORegistryEntryCreateCFProperty(entry: IoHandle; key: CFTypeRef; alloc: pointer;
                                     options: cuint): CFTypeRef
{.pop.}

const mainPort = 0.cuint       # kIOMainPortDefault

proc `=destroy`(e: IoEntry) =
  if e.handle != 0: discard IOObjectRelease(e.handle)

proc `=wasMoved`(e: var IoEntry) = e.handle = 0

proc `=copy`(dst: var IoEntry; src: IoEntry) =
  if dst.handle == src.handle: return
  `=destroy`(dst)
  `=wasMoved`(dst)
  if src.handle != 0 and IOObjectRetain(src.handle) == 0: dst.handle = src.handle

proc handle*(e: IoEntry): IoHandle = e.handle   ## for passing to C; valid while `e` lives
proc isNil*(e: IoEntry): bool = e.handle == 0

proc entryAt*(path: string): IoEntry =
  ## For example "IODeviceTree:/cpus".
  var path = path
  IoEntry(handle: IORegistryEntryFromPath(mainPort, path.toCString))

proc volumeEntry*(bsdName: string): IoEntry =
  ## The volume or disk with a name like "disk3s1s1".
  var name = bsdName
  # The call consumes the matching dictionary.
  IoEntry(handle: IOServiceGetMatchingService(
    mainPort, IOBSDNameMatching(mainPort, 0, name.toCString)))

proc `[]`*(e: IoEntry; key: string): CF =
  ## A property of the entry; nil when it has none by that name.
  let k = cf(key)
  owned IORegistryEntryCreateCFProperty(e.handle, k.raw, nil, 0)

proc parent*(e: IoEntry): IoEntry =
  result = IoEntry()
  var up: IoHandle = 0
  if IORegistryEntryGetParentEntry(e.handle, "IOService", addr up) == 0:
    result = IoEntry(handle: up)

proc conformsTo*(e: IoEntry; class: string): bool =
  var class = class
  IOObjectConformsTo(e.handle, class.toCString) != 0

iterator entries(iter: IoHandle): IoEntry {.sideEffect.} =
  let owner = IoEntry(handle: iter)
  while true:
    let e = IoEntry(handle: IOIteratorNext(owner.handle))
    if e.isNil: break
    yield e

iterator services*(class: string): IoEntry {.sideEffect.} =
  ## Every running driver of a class.
  var iter: IoHandle = 0
  var name = class
  # The call consumes the matching dictionary.
  if IOServiceGetMatchingServices(mainPort, IOServiceMatching(name.toCString), addr iter) == 0:
    for e in entries(iter): yield e

iterator children*(e: IoEntry; plane: string): IoEntry {.sideEffect.} =
  var iter: IoHandle = 0
  var name = plane
  if IORegistryEntryGetChildIterator(e.handle, name.toCString, addr iter) == 0:
    for child in entries(iter): yield child
