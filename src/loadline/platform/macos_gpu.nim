## macOS GPUs via IOKit: every graphics driver publishes an `IOAccelerator`
## service whose "PerformanceStatistics" dictionary carries live utilization
## and memory figures. No root or private frameworks are needed: Activity
## Monitor's GPU History reads the same data.
##
## * Apple Silicon (AGXAccelerator): "model", "gpu-core-count", and
##   "In use system memory" (unified memory)
## * Intel Macs (AMD/Intel drivers): "vramUsedBytes", plus "VRAM,totalMB" on
##   the accelerator or its PCI parent

import std/strutils
import ../types

{.passL: "-framework IOKit -framework CoreFoundation".}
{.emit: """/*INCLUDESECTION*/
#include <IOKit/IOKitLib.h>
#include <CoreFoundation/CoreFoundation.h>
""".}

type
  IoObject = cuint
  CFTypeRef = pointer

var
  kCFAllocatorDefault {.importc, nodecl.}: pointer
  kCFNumberSInt64Type {.importc, nodecl.}: cint
  kCFStringEncodingUTF8 {.importc, nodecl.}: uint32

proc IOServiceMatching(name: cstring): pointer {.importc, nodecl.}
proc IOServiceGetMatchingServices(mainPort: cuint; matching: pointer;
                                  iter: ptr IoObject): cint {.importc, nodecl.}
proc IOIteratorNext(iter: IoObject): IoObject {.importc, nodecl.}
proc IOObjectRelease(obj: IoObject): cint {.importc, nodecl.}
proc IORegistryEntryCreateCFProperty(entry: IoObject; key: CFTypeRef; alloc: pointer;
                                     options: cuint): CFTypeRef {.importc, nodecl.}
proc IORegistryEntryGetParentEntry(entry: IoObject; plane: cstring;
                                   parent: ptr IoObject): cint {.importc, nodecl.}
proc CFStringCreateWithCString(alloc: pointer; s: cstring; enc: uint32): CFTypeRef {.importc, nodecl.}
proc CFStringGetCString(s: CFTypeRef; buf: cstring; size: clong; enc: uint32): bool {.importc, nodecl.}
proc CFRelease(obj: CFTypeRef) {.importc, nodecl.}
proc CFGetTypeID(obj: CFTypeRef): culong {.importc, nodecl.}
proc CFStringGetTypeID(): culong {.importc, nodecl.}
proc CFNumberGetTypeID(): culong {.importc, nodecl.}
proc CFDataGetTypeID(): culong {.importc, nodecl.}
proc CFDictionaryGetTypeID(): culong {.importc, nodecl.}
proc CFNumberGetValue(n: CFTypeRef; typ: cint; value: pointer): bool {.importc, nodecl.}
proc CFDataGetLength(d: CFTypeRef): clong {.importc, nodecl.}
proc CFDataGetBytePtr(d: CFTypeRef): ptr char {.importc, nodecl.}
proc CFDictionaryGetValue(d, key: CFTypeRef): CFTypeRef {.importc, nodecl.}

template withCFString(name: untyped; s: string; body: untyped) =
  let name = CFStringCreateWithCString(kCFAllocatorDefault, s.cstring, kCFStringEncodingUTF8)
  try: body
  finally: CFRelease(name)

proc toNim(v: CFTypeRef): string =
  ## CFString or CFData (IOKit stores some names as NUL-terminated bytes).
  if v.isNil: return ""
  let t = CFGetTypeID(v)
  if t == CFStringGetTypeID():
    var buf: array[256, char]
    if CFStringGetCString(v, cast[cstring](addr buf[0]), buf.len, kCFStringEncodingUTF8):
      result = $cast[cstring](addr buf[0])
  elif t == CFDataGetTypeID():
    let n = CFDataGetLength(v).int
    if n > 0:
      result = newString(n)
      copyMem(addr result[0], CFDataGetBytePtr(v), n)
      result.setLen(result.cstring.len)

proc toInt(v: CFTypeRef): int64 =
  ## -1 when the value is missing or not a number.
  result = -1
  if not v.isNil and CFGetTypeID(v) == CFNumberGetTypeID():
    discard CFNumberGetValue(v, kCFNumberSInt64Type, addr result)

proc stringProp(entry: IoObject; key: string): string =
  withCFString(k, key):
    let v = IORegistryEntryCreateCFProperty(entry, k, kCFAllocatorDefault, 0)
    if not v.isNil:
      result = toNim(v)
      CFRelease(v)

proc intProp(entry: IoObject; key: string): int64 =
  result = -1
  withCFString(k, key):
    let v = IORegistryEntryCreateCFProperty(entry, k, kCFAllocatorDefault, 0)
    if not v.isNil:
      result = toInt(v)
      CFRelease(v)

proc dictInt(dict: CFTypeRef; key: string): int64 =
  withCFString(k, key):
    result = toInt(CFDictionaryGetValue(dict, k))

proc parentEntry(entry: IoObject): IoObject =
  if IORegistryEntryGetParentEntry(entry, "IOService", addr result) != 0: result = 0

proc readGpus*(): seq[GpuReading] =
  var iter: IoObject
  # 0 = kIOMainPortDefault. IOServiceGetMatchingServices consumes the dict.
  if IOServiceGetMatchingServices(0, IOServiceMatching("IOAccelerator"), addr iter) != 0:
    return
  defer: discard IOObjectRelease(iter)
  while true:
    let acc = IOIteratorNext(iter)
    if acc == 0: break
    defer: discard IOObjectRelease(acc)
    let parent = parentEntry(acc)
    defer:
      if parent != 0: discard IOObjectRelease(parent)

    var g = GpuReading(utilization: -1, temperature: -1)
    g.name = stringProp(acc, "model")
    if g.name.len == 0 and parent != 0: g.name = stringProp(parent, "model")
    let cores = intProp(acc, "gpu-core-count")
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

    var vramMB = intProp(acc, "VRAM,totalMB")
    if vramMB < 0 and parent != 0: vramMB = intProp(parent, "VRAM,totalMB")
    if vramMB > 0 and not g.unified: g.memTotal = vramMB.uint64 * 1024 * 1024

    withCFString(k, "PerformanceStatistics"):
      let stats = IORegistryEntryCreateCFProperty(acc, k, kCFAllocatorDefault, 0)
      if not stats.isNil:
        if CFGetTypeID(stats) == CFDictionaryGetTypeID():
          let util = dictInt(stats, "Device Utilization %")
          if util >= 0: g.utilization = min(util.float, 100.0)
          let inUse = dictInt(stats, "In use system memory")    # Apple Silicon
          let vramUsed = dictInt(stats, "vramUsedBytes")         # discrete GPUs
          if inUse > 0: g.memUsed = inUse.uint64
          elif vramUsed > 0: g.memUsed = vramUsed.uint64
        CFRelease(stats)
    result.add g
