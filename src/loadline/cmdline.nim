## Command lines of running processes, read only when the page asks for them:
## they can be long, and may hold secrets, so they aren't part of the samples
## that `--dump` and `--serve` give out.

when defined(nimony):
  {.feature: "v2".}

import std/unicode
when not defined(windows): import std/os
when defined(nimony): import compat
when defined(linux): import std/strutils

proc validUtf8*(s: string): string =
  ## With bytes that aren't UTF-8 replaced, as arguments can hold any bytes.
  result = s
  while true:
    let bad = result.validateUtf8
    if bad < 0: return
    result[bad] = '?'

when not defined(windows):
  proc joined(args: seq[string]): string =
    ## As it could be typed in a shell, so arguments with spaces are quoted.
    args.quoteShellCommand.validUtf8

when defined(macosx):
  proc sysctl(name: ptr cint; count: cuint; old: pointer; oldLen: ptr csize_t; new: pointer;
              newLen: csize_t): cint {.importc, header: "<sys/sysctl.h>".}
  var
    CTL_KERN {.importc, header: "<sys/sysctl.h>".}: cint
    KERN_ARGMAX {.importc, header: "<sys/sysctl.h>".}: cint
    KERN_PROCARGS2 {.importc, header: "<sys/sysctl.h>".}: cint

  proc parseProcArgs*(data: openArray[char]): seq[string] =
    ## From KERN_PROCARGS2: the number of arguments, the program's path, zeros
    ## up to the next word, then the arguments (and the environment, which is
    ## left out), each ending in a zero.
    result = @[]
    if data.len < sizeof(cint): return
    var count: cint = 0
    copyMem(addr count, unsafeAddr data[0], sizeof(cint))
    var i = sizeof(cint)
    while i < data.len and data[i] != '\0': inc i
    while i < data.len and data[i] == '\0': inc i
    while result.len < count and i < data.len:
      var arg = ""
      while i < data.len and data[i] != '\0':
        arg.add data[i]
        inc i
      inc i
      result.add arg

  proc commandLines*(pids: openArray[int]): seq[string] =
    ## One for each PID; "" if it is gone or belongs to another user.
    result = @[]
    var size: cint = 0
    var len = sizeof(size).csize_t
    var name: array[3, cint] = [CTL_KERN, KERN_ARGMAX, 0.cint]
    if sysctl(addr name[0], 2, addr size, addr len, nil, 0) != 0: size = cint(1 shl 20)
    var buffer = newSeq[char](size.int)
    name[1] = KERN_PROCARGS2
    for pid in pids:
      name[2] = pid.cint
      len = buffer.len.csize_t
      result.add(
        if sysctl(addr name[0], 3, addr buffer[0], addr len, nil, 0) != 0: ""
        else: parseProcArgs(buffer.toOpenArray(0, len.int - 1)).joined)

elif defined(linux):
  proc commandLines*(pids: openArray[int]): seq[string] =
    ## One for each PID; "" if it is gone or a kernel thread.
    for pid in pids:
      var args = ""
      try: args = readFile("/proc/" & $pid & "/cmdline")
      except IOError, OSError: discard
      args.removeSuffix('\0')
      result.add(if args.len == 0: "" else: args.split('\0').joined)

elif defined(windows):
  import std/widestrs

  type UnicodeString = object
    length, capacity: uint16   # bytes
    text: ptr UncheckedArray[Utf16Char]

  proc OpenProcess(access: uint32; inherit: int32; pid: uint32): pointer {.
    stdcall, dynlib: "kernel32", importc.}
  proc CloseHandle(h: pointer): int32 {.stdcall, dynlib: "kernel32", importc.}
  proc NtQueryInformationProcess(h: pointer; kind: int32; data: pointer; size: uint32;
                                 needed: ptr uint32): int32 {.stdcall, dynlib: "ntdll", importc.}

  proc commandLine(pid: int): string =
    const
      queryLimited = 0x1000'u32          # PROCESS_QUERY_LIMITED_INFORMATION
      commandLineInformation = 60'i32    # Windows 8.1 and later
    let h = OpenProcess(queryLimited, 0, pid.uint32)
    if h == nil: return
    defer: discard CloseHandle(h)
    var needed: uint32
    discard NtQueryInformationProcess(h, commandLineInformation, nil, 0, addr needed)
    if needed < sizeof(UnicodeString).uint32: return
    var data = newSeq[uint64](needed.int div 8 + 1)   # aligned for the pointer in it
    if NtQueryInformationProcess(h, commandLineInformation, addr data[0], needed, addr needed) < 0:
      return
    let s = cast[ptr UnicodeString](addr data[0])
    let units = s.length.int div 2
    if units == 0 or s.text == nil: return
    var wide = newWideCString(units)
    for i in 0 ..< units: wide[i] = s.text[i]
    result = ($wide).strip

  proc commandLines*(pids: openArray[int]): seq[string] =
    ## One for each PID; "" if it is gone or protected.
    for pid in pids: result.add commandLine(pid)
