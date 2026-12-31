## Names and program files of processes on macOS and Linux. Both kernels cut
## a process's name short, so one that fills the space is completed from the
## name of its program file: "Google Chrome Helper (Rendere" is really
## "Google Chrome Helper (Renderer)".
##
## The process list and the process actions both get names here: an action
## goes ahead only if the PID still has the name the list showed.

when defined(nimony):
  {.feature: "v2".}

import std/[os, strutils]

proc completeName*(short: string; limit: int; candidates: varargs[string]): string =
  ## The file name of the first candidate path that `short`, cut at `limit`
  ## bytes, is the start of; `short` itself if it wasn't cut or none matches.
  if short.len >= limit:
    for path in candidates:
      let name = path.extractFilename
      if name.len > short.len and name.startsWith(short): return name
  short

when defined(macosx):
  import compat

  const nameLimit = 31   # 2 * MAXCOMLEN with the terminating zero

  proc proc_name(pid: cint; buffer: pointer; size: uint32): cint {.importc, header: "<libproc.h>".}
  proc proc_pidpath(pid: cint; buffer: pointer; size: uint32): cint {.importc, header: "<libproc.h>".}

  proc programPath*(pid: int): string =
    var buf {.noinit.}: array[4096, char]   # PROC_PIDPATHINFO_MAXSIZE
    if proc_pidpath(pid.cint, addr buf[0], buf.len.uint32) <= 0: return ""
    textAt(addr buf[0])

  proc processName*(pid: int): string =
    ## "" if there is no such process.
    var buf {.noinit.}: array[256, char]
    if proc_name(pid.cint, addr buf[0], buf.len.uint32) <= 0: return ""
    result = textAt(addr buf[0])
    if result.len >= nameLimit: result = completeName(result, nameLimit, programPath(pid))

elif defined(linux):
  const nameLimit = 15   # TASK_COMM_LEN with the terminating zero

  proc programPath*(pid: int): string =
    try:
      result = expandSymlink("/proc/" & $pid & "/exe")
      result.removeSuffix(" (deleted)")
    except OSError: discard

  proc fullName*(pid: int; short: string): string =
    ## `short`: the command name from /proc/<pid>/stat.
    if short.len < nameLimit: return short
    # The command line is readable for everyone's processes, unlike `exe`. A
    # script's own path comes after its interpreter's.
    try:
      let args = readFile("/proc/" & $pid & "/cmdline").split('\0')
      completeName(short, nameLimit, args[0 ..< min(2, args.len)])
    except IOError, OSError: short

  proc processName*(pid: int): string =
    ## "" if there is no such process.
    try:
      let stat = readFile("/proc/" & $pid & "/stat")
      # The name is in parentheses and may itself contain ")".
      let (a, b) = (stat.find('('), stat.rfind(')'))
      if a >= 0 and b > a: result = fullName(pid, stat[a + 1 ..< b])
    except IOError, OSError: discard
