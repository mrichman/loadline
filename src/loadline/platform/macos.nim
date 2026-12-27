## macOS backend: Mach host statistics, sysctl, getmntinfo and libproc.
##
## C types are imported by name from the system headers, so the C compiler
## checks every field access against the real struct layout.

import std/[options, posix, strutils, times]
import ../types
import macos_gpu, macos_cpu, macos_disk

{.emit: """/*INCLUDESECTION*/
#include <sys/types.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <sys/mount.h>
#include <net/if.h>
#include <net/if_types.h>
#include <net/if_mib.h>
#include <net/route.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <libproc.h>
""".}

type
  MachPort = cuint
  KernReturn = cint

  VmStats64 {.importc: "vm_statistics64_data_t", nodecl.} = object
    free_count, active_count, inactive_count, wire_count: uint32
    internal_page_count, purgeable_count, compressor_page_count: uint32

  XswUsage {.importc: "struct xsw_usage", nodecl.} = object
    xsu_total, xsu_avail, xsu_used: uint64

  StatfsC {.importc: "struct statfs", nodecl.} = object
    f_bsize: uint32
    f_blocks, f_bfree, f_bavail: uint64
    f_flags: uint32
    f_fstypename: array[16, char]
    f_mntonname: array[1024, char]

  IfData64 {.importc: "struct if_data64", nodecl.} = object
    ifi_type: uint8
    ifi_ibytes, ifi_obytes: uint64

  IfMsghdr2 {.importc: "struct if_msghdr2", nodecl.} = object
    ifm_msglen: cushort
    ifm_type: uint8
    ifm_index: cushort
    ifm_data: IfData64

  IfMibData {.importc: "struct ifmibdata", nodecl.} = object
    ifmd_data: IfData64

  ProcTaskInfo {.importc: "struct proc_taskinfo", nodecl.} = object
    pti_resident_size, pti_total_user, pti_total_system: uint64
  ProcBsdInfo {.importc: "struct proc_bsdinfo", nodecl.} = object
    pbi_ppid: uint32
  ProcTaskAllInfo {.importc: "struct proc_taskallinfo", nodecl.} = object
    pbsd: ProcBsdInfo
    ptinfo: ProcTaskInfo
  RusageV2 {.importc: "struct rusage_info_v2", nodecl.} = object
    ri_diskio_bytesread, ri_diskio_byteswritten, ri_phys_footprint: uint64

  MachTimebase {.importc: "mach_timebase_info_data_t", nodecl.} = object
    numer, denom: uint32

var
  machTaskSelf {.importc: "mach_task_self_", nodecl.}: MachPort
  vm_kernel_page_size {.importc, nodecl.}: uint
  HOST_VM_INFO64 {.importc, nodecl.}: cint
  HOST_VM_INFO64_COUNT {.importc, nodecl.}: cuint
  PROCESSOR_CPU_LOAD_INFO {.importc, nodecl.}: cint
  CPU_STATE_MAX {.importc, nodecl.}: cint
  CPU_STATE_IDLE {.importc, nodecl.}: cint
  CPU_STATE_USER {.importc, nodecl.}: cint
  CPU_STATE_SYSTEM {.importc, nodecl.}: cint
  CPU_STATE_NICE {.importc, nodecl.}: cint
  MNT_LOCAL {.importc, nodecl.}: uint32
  MNT_DONTBROWSE {.importc, nodecl.}: uint32
  MNT_NOWAIT {.importc, nodecl.}: cint
  CTL_NET {.importc, nodecl.}: cint
  PF_ROUTE {.importc, nodecl.}: cint
  NET_RT_IFLIST2 {.importc, nodecl.}: cint
  PF_LINK {.importc, nodecl.}: cint
  NETLINK_GENERIC {.importc, nodecl.}: cint
  IFMIB_IFDATA {.importc, nodecl.}: cint
  IFDATA_GENERAL {.importc, nodecl.}: cint
  RTM_IFINFO2 {.importc, nodecl.}: uint8
  IFT_ETHER {.importc, nodecl.}: uint8
  PROC_PIDTASKALLINFO {.importc, nodecl.}: cint
  RUSAGE_INFO_V2 {.importc, nodecl.}: cint

proc mach_host_self(): MachPort {.importc, nodecl.}
proc host_processor_info(host: MachPort; flavor: cint; outCount: ptr cuint;
                         info: ptr ptr cint; infoCnt: ptr cuint): KernReturn {.importc, nodecl.}
proc host_statistics64(host: MachPort; flavor: cint; info: pointer;
                       count: ptr cuint): KernReturn {.importc, nodecl.}
proc vm_deallocate(task: MachPort; address, size: uint): KernReturn {.importc, nodecl.}
proc mach_timebase_info(info: ptr MachTimebase): KernReturn {.importc, nodecl.}
proc sysctlbyname(name: cstring; oldp: pointer; oldlenp: ptr csize_t;
                  newp: pointer; newlen: csize_t): cint {.importc, nodecl.}
proc sysctl(name: ptr cint; namelen: cuint; oldp: pointer; oldlenp: ptr csize_t;
            newp: pointer; newlen: csize_t): cint {.importc, nodecl.}
proc getmntinfo(mntbufp: ptr ptr StatfsC; flags: cint): cint {.importc, nodecl.}
proc getloadavg(loadavg: ptr cdouble; nelem: cint): cint {.importc, header: "<stdlib.h>".}
proc proc_listallpids(buffer: pointer; buffersize: cint): cint {.importc, nodecl.}
proc proc_pidinfo(pid, flavor: cint; arg: uint64; buffer: pointer;
                  buffersize: cint): cint {.importc, nodecl.}
proc proc_name(pid: cint; buffer: pointer; buffersize: uint32): cint {.importc, nodecl.}
proc proc_pid_rusage(pid, flavor: cint; buffer: ptr pointer): cint {.importc, nodecl.}

let host = mach_host_self()   # cached: every call allocates a send right

var timebase: MachTimebase
discard mach_timebase_info(addr timebase)

proc sysctlStr(name: string): string =
  var size: csize_t
  if sysctlbyname(name, nil, addr size, nil, 0) != 0 or size == 0: return ""
  result = newString(size.int)
  if sysctlbyname(name, addr result[0], addr size, nil, 0) != 0: return ""
  result.setLen(result.cstring.len)

proc sysctlVal[T](name: string; fallback: T): T =
  var size = csize_t(sizeof(T))
  if sysctlbyname(name, addr result, addr size, nil, 0) != 0: result = fallback

proc toStr(a: openArray[char]): string = $cast[cstring](unsafeAddr a[0])

proc staticInfo*(): StaticInfo =
  var u: Utsname
  discard uname(u)
  result.hostname = sysctlStr("kern.hostname")
  result.osName = "macOS " & sysctlStr("kern.osproductversion")
  result.kernel = $cast[cstring](addr u.sysname[0]) & " " & $cast[cstring](addr u.release[0])
  result.arch = $cast[cstring](addr u.machine[0])
  result.cpuModel = sysctlStr("machdep.cpu.brand_string")
  result.logicalCores = sysctlVal[cint]("hw.logicalcpu", 1).int
  result.physicalCores = sysctlVal[cint]("hw.physicalcpu", 1).int
  result.totalMemory = sysctlVal[uint64]("hw.memsize", 0)
  result.coreKinds = coreKinds()

proc readCpu(r: var Reading) =
  var
    cpuCount, infoCount: cuint
    info: ptr cint
  if host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, addr cpuCount,
                         addr info, addr infoCount) != 0:
    return
  let ticks = cast[ptr UncheckedArray[cuint]](info)
  let states = CPU_STATE_MAX.int
  for i in 0 ..< cpuCount.int:
    template t(state: untyped): uint64 = ticks[i * states + state.int].uint64
    let core = CpuTicks(user: t(CPU_STATE_USER) + t(CPU_STATE_NICE),
                        system: t(CPU_STATE_SYSTEM), idle: t(CPU_STATE_IDLE))
    r.cpuCores.add core
    r.cpuTotal.user += core.user
    r.cpuTotal.system += core.system
    r.cpuTotal.idle += core.idle
  discard vm_deallocate(machTaskSelf, cast[uint](info),
                        infoCount.uint * sizeof(cint).uint)

proc readMem(r: var Reading) =
  r.mem.total = sysctlVal[uint64]("hw.memsize", 0)
  var
    vm: VmStats64
    count = HOST_VM_INFO64_COUNT
  if host_statistics64(host, HOST_VM_INFO64, addr vm, addr count) == 0:
    # Same definition as Activity Monitor's "Memory Used":
    # app memory (anonymous minus purgeable) + wired + compressed.
    let page = vm_kernel_page_size.uint64
    var split = MemSplit(
      app: (vm.internal_page_count - min(vm.purgeable_count, vm.internal_page_count)).uint64 * page,
      wired: vm.wire_count.uint64 * page,
      compressed: vm.compressor_page_count.uint64 * page)
    r.mem.used = min(split.app + split.wired + split.compressed, r.mem.total)
    # The first is the free share that `memory_pressure` prints.
    split.pressure = 100 - clamp(sysctlVal[cint]("kern.memorystatus_level", 100), 0, 100).float
    split.level = case sysctlVal[cint]("kern.memorystatus_vm_pressure_level", 1)
                  of 2: "Warning"
                  of 4: "Critical"
                  else: "Normal"
    r.mem.split = some split
  r.mem.available = r.mem.total - r.mem.used
  let swap = sysctlVal[XswUsage]("vm.swapusage", XswUsage())
  r.mem.swapTotal = swap.xsu_total
  r.mem.swapUsed = swap.xsu_used

proc readDisks(r: var Reading) =
  var mounts: ptr StatfsC
  let n = getmntinfo(addr mounts, MNT_NOWAIT)
  let arr = cast[ptr UncheckedArray[StatfsC]](mounts)
  for i in 0 ..< n.int:
    let m = arr[i]
    let mount = toStr(m.f_mntonname)
    # "/" plus user-visible volumes; skips the APFS system helper volumes
    # (Preboot, VM, Update, ...) that live under /System/Volumes.
    if (m.f_flags and MNT_LOCAL) == 0 or (m.f_flags and MNT_DONTBROWSE) != 0: continue
    if mount.startsWith("/System/Volumes/") or m.f_blocks == 0: continue
    r.disks.add DiskReading(mount: mount, fsType: toStr(m.f_fstypename),
                            total: m.f_blocks * m.f_bsize.uint64,
                            free: freeSpace(mount, m.f_bavail * m.f_bsize.uint64))

proc readNet(r: var Reading) =
  # NET_RT_IFLIST2 lists the interfaces, but recent macOS wraps its byte counts
  # at 4 GiB (as getifaddrs always did), so those come from the interface MIB.
  var mib = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
  var size: csize_t
  if sysctl(addr mib[0], 6, nil, addr size, nil, 0) != 0: return
  var buf = newSeq[byte](size.int)
  if sysctl(addr mib[0], 6, addr buf[0], addr size, nil, 0) != 0: return
  var off = 0
  while off < size.int:
    let msg = cast[ptr IfMsghdr2](addr buf[off])
    if msg.ifm_msglen == 0: break
    # Physical Ethernet/Wi-Fi only, so VPN tunnels and bridges don't count twice.
    if msg.ifm_type == RTM_IFINFO2 and msg.ifm_data.ifi_type == IFT_ETHER:
      var mib = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, msg.ifm_index.cint, IFDATA_GENERAL]
      var data: IfMibData
      var len = csize_t(sizeof(data))
      if sysctl(addr mib[0], 6, addr data, addr len, nil, 0) == 0:
        r.net.rxBytes += data.ifmd_data.ifi_ibytes
        r.net.txBytes += data.ifmd_data.ifi_obytes
    off += msg.ifm_msglen.int

proc readProcs(r: var Reading) =
  var pids = newSeq[cint](4096)
  var n: int
  while true:
    n = proc_listallpids(addr pids[0], cint(pids.len * sizeof(cint))).int
    if n < pids.len: break
    pids.setLen(pids.len * 2)
  r.procCount = max(n, 0)
  let nsPerTick = timebase.numer.float / max(timebase.denom, 1).float
  var nameBuf: array[256, char]
  for i in 0 ..< max(n, 0):
    let pid = pids[i]
    if pid == 0: continue
    var all: ProcTaskAllInfo
    # Fails with EPERM for other users' processes unless running as root.
    if proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, addr all, sizeof(ProcTaskAllInfo).cint) <= 0:
      continue
    if proc_name(pid, addr nameBuf[0], nameBuf.len.uint32) <= 0: continue
    let ti = all.ptinfo
    var p = ProcReading(
      pid: pid.int, ppid: all.pbsd.pbi_ppid.int, name: toStr(nameBuf),
      cpuSeconds: (ti.pti_total_user + ti.pti_total_system).float * nsPerTick / 1e9,
      rssBytes: ti.pti_resident_size)
    var ru: RusageV2
    if proc_pid_rusage(pid, RUSAGE_INFO_V2, cast[ptr pointer](addr ru)) == 0:
      p.ioKnown = true
      p.readBytes = ru.ri_diskio_bytesread
      p.writeBytes = ru.ri_diskio_byteswritten
      p.footprintBytes = ru.ri_phys_footprint
    r.procs.add p

proc reading*(): Reading =
  readCpu(result)
  result.cpuFreqMHz = cpuFreqs()
  result.cpuTempC = cpuTemp()
  readMem(result)
  readDisks(result)
  result.drive = readDrive()
  readNet(result)
  result.gpus = readGpus()
  readProcs(result)
  let boot = sysctlVal[Timeval]("kern.boottime", Timeval())
  result.uptimeSec = epochTime() - (boot.tv_sec.float + boot.tv_usec.float / 1e6)
  var load: array[3, cdouble]
  if getloadavg(addr load[0], 3) == 3:
    result.loadAvg = @[load[0].float, load[1], load[2]]
