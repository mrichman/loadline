## Windows backend: Win32 / NT APIs (kernel32, ntdll, psapi, iphlpapi).
##
## Struct types come from the Windows SDK headers (MinGW-w64 or MSVC), so the
## C compiler checks every field access against the real layout.

import std/[strutils, widestrs]
import ../types
import windows_gpu, windows_cpu

{.emit: """/*INCLUDESECTION*/
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#include <winsock2.h>
#include <ws2tcpip.h>   /* ws2ipdef.h: required for MIB_IF_ROW2 in netioapi.h */
#include <windows.h>
#include <tlhelp32.h>
#include <psapi.h>
#include <iphlpapi.h>
#include <netioapi.h>
""".}

{.passL: "-lpsapi -liphlpapi -ladvapi32".}

type
  BOOL = int32
  DWORD = culong   # C "unsigned long": 32-bit on Windows, and what <windows.h> declares
  HANDLE = pointer
  FILETIME {.importc, nodecl.} = object
    dwLowDateTime, dwHighDateTime: DWORD
  ULARGE_INTEGER {.importc, nodecl, union.} = object
    QuadPart: uint64

  MEMORYSTATUSEX {.importc, nodecl.} = object
    dwLength: DWORD
    ullTotalPhys, ullAvailPhys, ullTotalPageFile, ullAvailPageFile: uint64

  PROCESSENTRY32W {.importc, nodecl.} = object
    dwSize: DWORD
    th32ProcessID: DWORD
    th32ParentProcessID: DWORD
    szExeFile: array[260, Utf16Char]

  IO_COUNTERS {.importc, nodecl.} = object
    ReadTransferCount, WriteTransferCount: uint64

  PROCESS_MEMORY_COUNTERS {.importc, nodecl.} = object
    cb: DWORD
    WorkingSetSize: csize_t

  SYSTEM_LOGICAL_PROCESSOR_INFORMATION {.importc, nodecl.} = object
    Relationship: cint

  OSVERSIONINFOW {.importc, nodecl.} = object
    dwOSVersionInfoSize, dwMajorVersion, dwMinorVersion, dwBuildNumber: DWORD

  # Field names are C expressions, so a flag inside a nested bit field works too.
  MIB_IF_ROW2 {.importc, nodecl.} = object
    InOctets, OutOctets: uint64
    Type: DWORD
    OperStatus: cint
    isHardware {.importc: "InterfaceAndOperStatusFlags.HardwareInterface".}: uint8
  MIB_IF_TABLE2 {.importc, nodecl.} = object
    NumEntries: DWORD
    Table: UncheckedArray[MIB_IF_ROW2]

  # SYSTEM_PROCESSOR_PERFORMANCE_INFORMATION from ntdll (not in every SDK).
  ProcessorPerf = object
    idleTime, kernelTime, userTime: int64
    reserved1: array[2, int64]
    reserved2: uint32

var
  TH32CS_SNAPPROCESS {.importc, nodecl.}: DWORD
  PROCESS_QUERY_LIMITED_INFORMATION {.importc, nodecl.}: DWORD
  RelationProcessorCore {.importc, nodecl.}: cint
  DRIVE_FIXED {.importc, nodecl.}: cuint
  DRIVE_REMOVABLE {.importc, nodecl.}: cuint
  HKEY_LOCAL_MACHINE {.importc, nodecl.}: pointer
  RRF_RT_REG_SZ {.importc, nodecl.}: DWORD
  IF_TYPE_SOFTWARE_LOOPBACK {.importc, nodecl.}: DWORD
  IfOperStatusUp {.importc, nodecl.}: cint

{.push importc, nodecl, stdcall.}
proc GetSystemTimes(idle, kernel, user: ptr FILETIME): BOOL
proc GlobalMemoryStatusEx(buf: ptr MEMORYSTATUSEX): BOOL
proc GetTickCount64(): uint64
proc CreateToolhelp32Snapshot(flags, pid: DWORD): HANDLE
proc Process32FirstW(snap: HANDLE; entry: ptr PROCESSENTRY32W): BOOL
proc Process32NextW(snap: HANDLE; entry: ptr PROCESSENTRY32W): BOOL
proc OpenProcess(access: DWORD; inherit: BOOL; pid: DWORD): HANDLE
proc CloseHandle(h: HANDLE): BOOL
proc GetProcessTimes(h: HANDLE; creation, exit, kernel, user: ptr FILETIME): BOOL
proc GetProcessMemoryInfo(h: HANDLE; c: ptr PROCESS_MEMORY_COUNTERS; cb: DWORD): BOOL
proc GetProcessIoCounters(h: HANDLE; c: ptr IO_COUNTERS): BOOL
proc GetLogicalDriveStringsW(len: DWORD; buf: ptr Utf16Char): DWORD
proc GetDriveTypeW(root: ptr Utf16Char): cuint
proc GetDiskFreeSpaceExW(root: ptr Utf16Char; availToCaller, total, totalFree: ptr ULARGE_INTEGER): BOOL
proc GetVolumeInformationW(root: ptr Utf16Char; volName: ptr Utf16Char; volNameLen: DWORD;
                           serial, maxComp, flags: ptr DWORD;
                           fsName: ptr Utf16Char; fsNameLen: DWORD): BOOL
proc GetLogicalProcessorInformation(buf: ptr SYSTEM_LOGICAL_PROCESSOR_INFORMATION;
                                    len: ptr DWORD): BOOL
proc GetComputerNameW(buf: ptr Utf16Char; size: ptr DWORD): BOOL
proc RegGetValueW(key: pointer; subKey, value: WideCString; flags: DWORD;
                  typ: ptr DWORD; data: pointer; size: ptr DWORD): clong
proc GetIfTable2(table: ptr ptr MIB_IF_TABLE2): DWORD
proc FreeMibTable(table: pointer)
{.pop.}
proc NtQuerySystemInformation(cls: cint; info: pointer; len: culong;
                              retLen: ptr culong): clong {.stdcall, dynlib: "ntdll.dll", importc.}
proc RtlGetVersion(info: ptr OSVERSIONINFOW): clong {.stdcall, dynlib: "ntdll.dll", importc.}

const SystemProcessorPerformanceInformation = 8.cint
const INVALID_HANDLE_VALUE = cast[HANDLE](-1)

proc ft(t: FILETIME): uint64 = (t.dwHighDateTime.uint64 shl 32) or t.dwLowDateTime.uint64

proc wstr(buf: openArray[Utf16Char]): string =
  $cast[WideCString](unsafeAddr buf[0])

proc staticInfo*(): StaticInfo =
  var name: array[256, Utf16Char]
  var size = DWORD(name.len)
  if GetComputerNameW(addr name[0], addr size) != 0: result.hostname = wstr(name)
  var v = OSVERSIONINFOW(dwOSVersionInfoSize: DWORD(sizeof(OSVERSIONINFOW)))
  discard RtlGetVersion(addr v)
  let product = if v.dwMajorVersion == 10 and v.dwBuildNumber >= 22000: "11"
                else: $v.dwMajorVersion
  result.osName = "Windows " & product & " (build " & $v.dwBuildNumber & ")"
  result.kernel = "NT " & $v.dwMajorVersion & "." & $v.dwMinorVersion & "." & $v.dwBuildNumber
  result.arch = hostCPU
  var cpuName: array[256, Utf16Char]
  var cpuSize = DWORD(sizeof(cpuName))
  if RegGetValueW(HKEY_LOCAL_MACHINE,
                  newWideCString(r"HARDWARE\DESCRIPTION\System\CentralProcessor\0"),
                  newWideCString("ProcessorNameString"), RRF_RT_REG_SZ, nil,
                  addr cpuName[0], addr cpuSize) == 0:
    result.cpuModel = wstr(cpuName).strip
  var len: DWORD
  discard GetLogicalProcessorInformation(nil, addr len)
  let n = len.int div sizeof(SYSTEM_LOGICAL_PROCESSOR_INFORMATION)
  if n > 0:
    var infos = newSeq[SYSTEM_LOGICAL_PROCESSOR_INFORMATION](n)
    if GetLogicalProcessorInformation(addr infos[0], addr len) != 0:
      for info in infos:
        if info.Relationship == RelationProcessorCore: inc result.physicalCores
  var perf = newSeq[ProcessorPerf](256)
  var ret: culong
  if NtQuerySystemInformation(SystemProcessorPerformanceInformation, addr perf[0],
                              culong(perf.len * sizeof(ProcessorPerf)), addr ret) == 0:
    result.logicalCores = ret.int div sizeof(ProcessorPerf)
  result.logicalCores = max(result.logicalCores, 1)
  result.physicalCores = max(result.physicalCores, 1)
  var ms = MEMORYSTATUSEX(dwLength: DWORD(sizeof(MEMORYSTATUSEX)))
  if GlobalMemoryStatusEx(addr ms) != 0: result.totalMemory = ms.ullTotalPhys
  result.coreKinds = coreKinds()

proc readCpu(r: var Reading) =
  var idle, kernel, user: FILETIME
  if GetSystemTimes(addr idle, addr kernel, addr user) != 0:
    # Kernel time includes idle time.
    r.cpuTotal = CpuTicks(user: ft(user), idle: ft(idle),
                          system: ft(kernel) - min(ft(idle), ft(kernel)))
  var perf = newSeq[ProcessorPerf](256)
  var ret: culong
  if NtQuerySystemInformation(SystemProcessorPerformanceInformation, addr perf[0],
                              culong(perf.len * sizeof(ProcessorPerf)), addr ret) == 0:
    for i in 0 ..< ret.int div sizeof(ProcessorPerf):
      let p = perf[i]
      let (kernel, idle) = (p.kernelTime.uint64, p.idleTime.uint64)
      r.cpuCores.add CpuTicks(user: p.userTime.uint64, idle: idle,
                              system: kernel - min(idle, kernel))

proc readMem(r: var Reading) =
  var ms = MEMORYSTATUSEX(dwLength: DWORD(sizeof(MEMORYSTATUSEX)))
  if GlobalMemoryStatusEx(addr ms) == 0: return
  r.mem.total = ms.ullTotalPhys
  r.mem.available = ms.ullAvailPhys
  r.mem.used = ms.ullTotalPhys - ms.ullAvailPhys
  # The commit limit is RAM + page file; report the page-file share as swap.
  r.mem.swapTotal = ms.ullTotalPageFile - min(ms.ullTotalPhys, ms.ullTotalPageFile)
  let commitUsed = ms.ullTotalPageFile - ms.ullAvailPageFile
  r.mem.swapUsed = min(r.mem.swapTotal, commitUsed - min(commitUsed, r.mem.used))

proc readDisks(r: var Reading) =
  var buf: array[512, Utf16Char]
  let n = GetLogicalDriveStringsW(DWORD(buf.len), addr buf[0]).int
  var start = 0
  for i in 0 ..< min(n, buf.len):
    if buf[i].int16 != 0: continue
    let root = addr buf[start]
    start = i + 1
    let kind = GetDriveTypeW(root)
    if kind != DRIVE_FIXED and kind != DRIVE_REMOVABLE: continue
    var avail, total, totalFree: ULARGE_INTEGER
    if GetDiskFreeSpaceExW(root, addr avail, addr total, addr totalFree) == 0 or
       total.QuadPart == 0:
      continue
    var fsName: array[64, Utf16Char]
    discard GetVolumeInformationW(root, nil, 0, nil, nil, nil, addr fsName[0], DWORD(fsName.len))
    r.disks.add DiskReading(mount: $cast[WideCString](root), fsType: wstr(fsName),
                            total: total.QuadPart, free: avail.QuadPart)

proc readNet(r: var Reading) =
  var table: ptr MIB_IF_TABLE2
  if GetIfTable2(addr table) != 0: return
  defer: FreeMibTable(table)
  for i in 0 ..< table.NumEntries.int:
    let row = addr table.Table[i]
    # Filter drivers and virtual adapters repeat the same traffic, so only
    # hardware interfaces that are up count.
    if row.isHardware == 0 or row.Type == IF_TYPE_SOFTWARE_LOOPBACK or
       row.OperStatus != IfOperStatusUp: continue
    r.net.rxBytes += row.InOctets
    r.net.txBytes += row.OutOctets

proc readProcs(r: var Reading) =
  let snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0)
  if snap == INVALID_HANDLE_VALUE: return
  defer: discard CloseHandle(snap)
  var e = PROCESSENTRY32W(dwSize: DWORD(sizeof(PROCESSENTRY32W)))
  var ok = Process32FirstW(snap, addr e) != 0
  while ok:
    inc r.procCount
    let pid = e.th32ProcessID
    let h = if pid == 0: nil else: OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid)
    if h != nil:
      var creation, exit, kernel, user: FILETIME
      var mc = PROCESS_MEMORY_COUNTERS(cb: DWORD(sizeof(PROCESS_MEMORY_COUNTERS)))
      if GetProcessTimes(h, addr creation, addr exit, addr kernel, addr user) != 0:
        discard GetProcessMemoryInfo(h, addr mc, mc.cb)
        var p = ProcReading(pid: pid.int, ppid: e.th32ParentProcessID.int,
                            name: wstr(e.szExeFile),
                            cpuSeconds: float(ft(kernel) + ft(user)) / 1e7,
                            rssBytes: mc.WorkingSetSize.uint64)
        # Windows counts all I/O here (files, pipes, devices), not only disks.
        var io: IO_COUNTERS
        if GetProcessIoCounters(h, addr io) != 0:
          p.ioKnown = true
          p.readBytes = io.ReadTransferCount
          p.writeBytes = io.WriteTransferCount
        r.procs.add p
      discard CloseHandle(h)
    ok = Process32NextW(snap, addr e) != 0

proc reading*(): Reading =
  readCpu(result)
  result.cpuFreqMHz = cpuFreqs()
  result.cpuTempC = -1
  readMem(result)
  readDisks(result)
  readNet(result)
  result.gpus = readGpus()
  readProcs(result)
  result.uptimeSec = GetTickCount64().float / 1000
