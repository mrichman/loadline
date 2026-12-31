## The parts of macOS's CoreFoundation the sensors need, as Nim values.
##
## A `CF` owns one reference to a CoreFoundation object. Nim's destructors
## release it when it goes out of scope and copying one retains it, so the
## modules that read sensors never call CFRelease themselves.

when defined(nimony):
  {.feature: "v2".}

import ../compat

{.passL: "-framework CoreFoundation".}

type
  CFTypeRef* = pointer
  CF* = object
    raw: CFTypeRef

  DictKeyCallBacks {.importc: "CFDictionaryKeyCallBacks",
                     header: "<CoreFoundation/CoreFoundation.h>".} = object
  DictValueCallBacks {.importc: "CFDictionaryValueCallBacks",
                       header: "<CoreFoundation/CoreFoundation.h>".} = object

{.push importc, header: "<CoreFoundation/CoreFoundation.h>".}
var
  kCFNumberSInt64Type: cint
  kCFNumberSInt32Type: cint
  kCFStringEncodingUTF8: uint32
  kCFTypeDictionaryKeyCallBacks: DictKeyCallBacks
  kCFTypeDictionaryValueCallBacks: DictValueCallBacks
proc CFRetain(v: CFTypeRef): CFTypeRef
proc CFRelease(v: CFTypeRef)
proc CFGetTypeID(v: CFTypeRef): culong
proc CFStringGetTypeID(): culong
proc CFNumberGetTypeID(): culong
proc CFDataGetTypeID(): culong
proc CFDictionaryGetTypeID(): culong
proc CFArrayGetTypeID(): culong
proc CFStringCreateWithCString(alloc: pointer; s: cstring; enc: uint32): CFTypeRef
proc CFStringGetCString(s: CFTypeRef; buf: cstring; size: clong; enc: uint32): bool
proc CFNumberCreate(alloc: pointer; typ: cint; value: pointer): CFTypeRef
proc CFNumberGetValue(n: CFTypeRef; typ: cint; value: pointer): bool
proc CFDataGetLength(d: CFTypeRef): clong
proc CFDataGetBytePtr(d: CFTypeRef): ptr uint8
proc CFArrayGetCount(a: CFTypeRef): clong
proc CFArrayGetValueAtIndex(a: CFTypeRef; i: clong): CFTypeRef
proc CFDictionaryGetValue(d, key: CFTypeRef): CFTypeRef
proc CFDictionaryCreate(alloc: pointer; keys, values: ptr CFTypeRef; n: clong;
                        keyCb: ptr DictKeyCallBacks; valueCb: ptr DictValueCallBacks): CFTypeRef
proc CFDictionaryCreateMutableCopy(alloc: pointer; capacity: clong; d: CFTypeRef): CFTypeRef
{.pop.}

proc `=destroy`(v: CF) =
  if v.raw != nil: CFRelease(v.raw)

proc `=wasMoved`(v: var CF) = v.raw = nil

proc `=copy`(dst: var CF; src: CF) =
  if dst.raw == src.raw: return
  `=destroy`(dst)
  `=wasMoved`(dst)
  dst.raw = if src.raw != nil: CFRetain(src.raw) else: nil

proc owned*(p: CFTypeRef): CF =
  ## Takes over the reference from a function with Create or Copy in its name.
  CF(raw: p)

proc borrowed*(p: CFTypeRef): CF =
  ## Shares an object that something else owns (functions with Get in the name).
  CF(raw: if p != nil: CFRetain(p) else: nil)

proc raw*(v: CF): CFTypeRef = v.raw   ## for passing to C; valid while `v` lives
proc isNil*(v: CF): bool = v.raw == nil

proc isA(v: CF; typeId: culong): bool = v.raw != nil and CFGetTypeID(v.raw) == typeId

# ------------------------------------------------------------- Nim to CF

proc cf*(s: string): CF =
  var s = s
  owned CFStringCreateWithCString(nil, s.toCString, kCFStringEncodingUTF8)

proc cf*(n: int32): CF =
  owned CFNumberCreate(nil, kCFNumberSInt32Type, unsafeAddr n)

proc cfDict*(pairs: openArray[(string, CF)]): CF =
  var owners: seq[CF] = @[]      # keeps the keys alive until the dictionary has them
  var keys, values: seq[CFTypeRef] = @[]
  for (key, value) in pairs:
    owners.add cf(key)
    keys.add owners[^1].raw
    values.add value.raw
  if keys.len == 0: return CF()
  owned CFDictionaryCreate(nil, addr keys[0], addr values[0], keys.len.clong,
                           addr kCFTypeDictionaryKeyCallBacks,
                           addr kCFTypeDictionaryValueCallBacks)

proc mutableCopy*(dict: CF): CF =
  owned CFDictionaryCreateMutableCopy(nil, 0, dict.raw)

# ------------------------------------------------------------- CF to Nim

proc bytes*(v: CF): seq[byte] =
  ## The contents of a CFData; empty for anything else.
  result = @[]
  if v.isA(CFDataGetTypeID()):
    result = newSeq[byte](CFDataGetLength(v.raw).int)
    if result.len > 0: copyMem(addr result[0], CFDataGetBytePtr(v.raw), result.len)

proc str*(v: CF): string =
  ## A CFString, or a CFData with text (IOKit stores some names as
  ## NUL-terminated bytes); "" for anything else.
  result = ""
  if v.isA(CFStringGetTypeID()):
    var buf {.noinit.}: array[1024, char]
    if CFStringGetCString(v.raw, cast[cstring](addr buf[0]), buf.len, kCFStringEncodingUTF8):
      result = textAt(addr buf[0])
  else:
    for b in v.bytes:
      if b == 0: break
      result.add b.char

proc integer*(v: CF): int64 =
  ## -1 when the value is missing or not a number.
  result = -1
  if v.isA(CFNumberGetTypeID()):
    discard CFNumberGetValue(v.raw, kCFNumberSInt64Type, addr result)

proc isDict*(v: CF): bool = v.isA(CFDictionaryGetTypeID())

proc `[]`*(dict: CF; key: string): CF =
  ## Nil when there is no such key, or `dict` isn't a dictionary.
  result = CF()
  if dict.isDict:
    let k = cf(key)
    result = borrowed CFDictionaryGetValue(dict.raw, k.raw)

iterator items*(list: CF): CF {.sideEffect.} =
  ## The elements of a CFArray; none for anything else.
  if list.isA(CFArrayGetTypeID()):
    for i in 0 ..< CFArrayGetCount(list.raw):
      yield borrowed(CFArrayGetValueAtIndex(list.raw, i))
