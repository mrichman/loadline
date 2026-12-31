## Everything the details panel shows about one process beyond what each
## sample has: its program, user, start time, open files and connections. Read
## only while the panel is open.
##
## What the OS won't tell stays empty: other users' processes (unless running
## as administrator), and on Windows the working folder and the names of open
## files, which no public API gives.

when defined(nimony):
  {.feature: "v2".}

import std/algorithm
import cmdline, ports, procactions
export ProcSocket, SocketState

type ProcessDetails* = object
  found*: bool               ## false: it exited, or its PID now belongs to another program
  path*, command*: string
  user*, folder*: string
  started*: float            ## ms since 1970, 0 if unknown
  threads*: int              ## 0 if unknown
  descriptors*: int          ## open files, sockets and so on; handles on Windows. -1 if unknown
  files*: seq[string]
  connections*: seq[ProcSocket]
  ports*: seq[OpenPort]

when defined(macosx):
  when defined(nimony): import platform/nimony_posix
  else: import std/posix
  import compat

  type
    BsdInfo {.importc: "struct proc_bsdinfo", header: "<libproc.h>".} = object
      pbi_uid: uint32
      pbi_start_tvsec, pbi_start_tvusec: uint64
    TaskInfo {.importc: "struct proc_taskinfo", header: "<libproc.h>".} = object
      pti_threadnum: int32
    Path = array[1024, char]
    Folders {.importc: "struct proc_vnodepathinfo", header: "<libproc.h>".} = object
      current {.importc: "pvi_cdir.vip_path".}: Path
    FileInfo {.importc: "struct vnode_fdinfowithpath", header: "<libproc.h>".} = object
      path {.importc: "pvip.vip_path".}: Path
  var
    PROC_PIDTBSDINFO {.importc, header: "<libproc.h>".}: cint
    PROC_PIDTASKINFO {.importc, header: "<libproc.h>".}: cint
    PROC_PIDVNODEPATHINFO {.importc, header: "<libproc.h>".}: cint
    PROC_PIDFDVNODEPATHINFO {.importc, header: "<libproc.h>".}: cint
    PROX_FDTYPE_VNODE {.importc, header: "<libproc.h>".}: uint32
  proc proc_pidinfo(pid, flavor: cint; arg: uint64; buffer: pointer; size: cint): cint {.
    importc, header: "<libproc.h>".}
  proc proc_pidfdinfo(pid, fd, flavor: cint; buffer: pointer; size: cint): cint {.
    importc, header: "<libproc.h>".}

  template text(path: Path): string = textAt(addr path[0])

  proc readSystem(pid: int; d: var ProcessDetails) =
    var bsd {.noinit.}: BsdInfo
    if proc_pidinfo(pid.cint, PROC_PIDTBSDINFO, 0, addr bsd, sizeof(bsd).cint) == sizeof(bsd):
      d.started = bsd.pbi_start_tvsec.float * 1000 + bsd.pbi_start_tvusec.float / 1000
      let user = getpwuid(Uid(bsd.pbi_uid))
      d.user = if user != nil: $user.pw_name else: $bsd.pbi_uid
    var task {.noinit.}: TaskInfo
    if proc_pidinfo(pid.cint, PROC_PIDTASKINFO, 0, addr task, sizeof(task).cint) != sizeof(task):
      return   # not ours
    d.threads = task.pti_threadnum.int
    var folders {.noinit.}: Folders
    if proc_pidinfo(pid.cint, PROC_PIDVNODEPATHINFO, 0, addr folders,
                    sizeof(folders).cint) == sizeof(folders): d.folder = folders.current.text
    var fds: seq[FdInfo] = @[]
    d.descriptors = fileDescriptors(pid, fds)
    for i in 0 ..< d.descriptors:
      if fds[i].kind != PROX_FDTYPE_VNODE: continue
      var file {.noinit.}: FileInfo
      if proc_pidfdinfo(pid.cint, fds[i].fd, PROC_PIDFDVNODEPATHINFO, addr file,
                        sizeof(file).cint) == sizeof(file): d.files.add file.path.text

elif defined(linux):
  import std/[options, os, posix, strutils]
  import platform/linux_proc

  proc read(path: string): string =
    try: readFile(path) except IOError, OSError: ""

  proc readSystem(pid: int; d: var ProcessDetails) =
    let folder = "/proc/" & $pid
    let stat = parseStat(read(folder / "stat"))
    if stat.isSome:
      d.threads = stat.get.threads
      let boot = try: parseFloat(read("/proc/stat").fieldAfter("btime ")) except ValueError: 0.0
      if boot > 0:
        d.started = (boot + stat.get.startTicks.float / max(sysconf(SC_CLK_TCK).int, 1).float) * 1000
    let uid = read(folder / "status").fieldAfter("Uid:")
    d.user = uid
    try:
      let user = getpwuid(Uid(parseUInt(uid)))
      if user != nil: d.user = $user.pw_name
    except ValueError: discard
    try: d.folder = expandSymlink(folder / "cwd")
    except OSError: return   # another user's: nothing below is readable either
    d.descriptors = 0
    for _, fd in walkDir(folder / "fd"):
      inc d.descriptors
      try:
        let target = expandSymlink(fd)
        if target.startsWith("/"): d.files.add target   # not "socket:[123]"
      except OSError: discard

elif defined(windows):
  import std/widestrs

  type
    Handle = pointer
    ThreadEntry = object   # THREADENTRY32
      size, usage, threadId, ownerPid: uint32
      basePriority, deltaPriority: int32
      flags: uint32
  {.push stdcall, importc.}
  proc OpenProcess(access: uint32; inherit: int32; pid: uint32): Handle {.dynlib: "kernel32".}
  proc CloseHandle(h: Handle): int32 {.dynlib: "kernel32".}
  proc GetProcessTimes(h: Handle; created, exited, kernel, user: ptr uint64): int32 {.dynlib: "kernel32".}
  proc GetProcessHandleCount(h: Handle; count: ptr uint32): int32 {.dynlib: "kernel32".}
  proc CreateToolhelp32Snapshot(flags, pid: uint32): Handle {.dynlib: "kernel32".}
  proc Thread32First(snapshot: Handle; entry: ptr ThreadEntry): int32 {.dynlib: "kernel32".}
  proc Thread32Next(snapshot: Handle; entry: ptr ThreadEntry): int32 {.dynlib: "kernel32".}
  proc OpenProcessToken(h: Handle; access: uint32; token: ptr Handle): int32 {.dynlib: "advapi32".}
  proc GetTokenInformation(token: Handle; class: int32; info: pointer; size: uint32;
                           needed: ptr uint32): int32 {.dynlib: "advapi32".}
  proc LookupAccountSidW(system: WideCString; sid: pointer; name: WideCString; nameLen: ptr uint32;
                         domain: WideCString; domainLen: ptr uint32; use: ptr int32): int32 {.
    dynlib: "advapi32".}
  {.pop.}

  proc userOf(process: Handle): string =
    const
      tokenQuery = 8'u32
      tokenUser = 1'i32
    var token: Handle
    if OpenProcessToken(process, tokenQuery, addr token) == 0: return
    defer: discard CloseHandle(token)
    var info: array[64, uint64]   # a TOKEN_USER: a pointer to the SID, which follows it
    var needed: uint32
    if GetTokenInformation(token, tokenUser, addr info, sizeof(info).uint32, addr needed) == 0: return
    var nameLen, domainLen = 256'u32
    let name = newWideCString(256)
    let domain = newWideCString(256)
    var use: int32
    if LookupAccountSidW(nil, cast[pointer](info[0]), name, addr nameLen, domain, addr domainLen,
                         addr use) != 0: result = $name

  proc readSystem(pid: int; d: var ProcessDetails) =
    const
      queryLimited = 0x1000'u32   # PROCESS_QUERY_LIMITED_INFORMATION
      snapThreads = 4'u32         # TH32CS_SNAPTHREAD
      unixEpoch = 116_444_736_000_000_000'u64   # in 100 ns since 1601
    let h = OpenProcess(queryLimited, 0, pid.uint32)
    if h == nil: return
    defer: discard CloseHandle(h)
    var created, exited, kernel, user: uint64
    if GetProcessTimes(h, addr created, addr exited, addr kernel, addr user) != 0 and
       created > unixEpoch: d.started = float(created - unixEpoch) / 10_000
    var handles: uint32
    if GetProcessHandleCount(h, addr handles) != 0: d.descriptors = handles.int
    d.user = userOf(h)
    let threads = CreateToolhelp32Snapshot(snapThreads, 0)
    if cast[int](threads) == -1: return
    defer: discard CloseHandle(threads)
    var entry = ThreadEntry(size: sizeof(ThreadEntry).uint32)
    var more = Thread32First(threads, addr entry) != 0
    while more:
      if entry.ownerPid == pid.uint32: inc d.threads
      more = Thread32Next(threads, addr entry) != 0

proc alphabetical(a, b: string): int = cmp(a, b)

proc readDetails*(pid: int; name: string): ProcessDetails =
  ## `name` must still match the PID, as for the actions.
  result = ProcessDetails(descriptors: -1)
  if processName(pid) != name: return
  result.found = true
  result.path = programPath(pid)
  result.command = commandLines([pid])[0]
  readSystem(pid, result)
  var files = move(result.files)
  files.sort(alphabetical)
  result.files = @[]
  for i, file in files:
    if i == 0 or file != files[i - 1]: result.files.add file.validUtf8
  result.folder = result.folder.validUtf8
  result.path = result.path.validUtf8
  result.connections = connections(pid)
  result.ports = openPorts([pid])
