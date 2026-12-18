## Linux backend: everything comes from /proc plus statvfs for disk space.

import std/[os, posix, strutils, sets, parseutils]
import ../types
import linux_gpu, linux_cpu

proc getloadavg(loadavg: ptr cdouble; nelem: cint): cint {.importc, header: "<stdlib.h>".}

let
  clockTicks = max(sysconf(SC_CLK_TCK).int, 1).float
  pageSize = max(sysconf(SC_PAGESIZE).int, 4096).uint64

proc readFileSafe(path: string): string =
  try: readFile(path) except IOError, OSError: ""

proc osRelease(): string =
  for line in readFileSafe("/etc/os-release").splitLines:
    if line.startsWith("PRETTY_NAME="):
      return line["PRETTY_NAME=".len .. ^1].strip(chars = {'"', '\''})
  "Linux"

proc staticInfo*(): StaticInfo =
  var u: Utsname
  discard uname(u)
  result.hostname = $cast[cstring](addr u.nodename[0])
  result.osName = osRelease()
  result.kernel = $cast[cstring](addr u.sysname[0]) & " " & $cast[cstring](addr u.release[0])
  result.arch = $cast[cstring](addr u.machine[0])
  var cores = initHashSet[string]()
  var physId = ""
  for line in readFileSafe("/proc/cpuinfo").splitLines:
    let parts = line.split(':', maxsplit = 1)
    if parts.len != 2: continue
    let (key, val) = (parts[0].strip, parts[1].strip)
    case key
    of "model name", "Model", "Hardware", "cpu model":
      if result.cpuModel.len == 0: result.cpuModel = val
    of "physical id": physId = val
    of "core id": cores.incl physId & ":" & val
    of "processor": inc result.logicalCores
    else: discard
  if result.cpuModel.len == 0: result.cpuModel = result.arch & " processor"
  result.logicalCores = max(result.logicalCores, 1)
  # ARM kernels usually don't report core ids; assume one thread per core.
  result.physicalCores = if cores.len > 0: cores.len else: result.logicalCores
  for line in readFileSafe("/proc/meminfo").splitLines:
    if line.startsWith("MemTotal:"):
      result.totalMemory = parseBiggestUInt(line.splitWhitespace[1]).uint64 * 1024
  result.coreKinds = coreKinds(result.logicalCores)

proc parseCpuLine(line: string): CpuTicks =
  # cpuN user nice system idle iowait irq softirq steal guest guest_nice
  # (guest time is already counted in user/nice)
  let f = line.splitWhitespace
  for i in 1 .. min(f.high, 8):
    let v = parseBiggestUInt(f[i]).uint64
    case i
    of 1, 2: result.user += v
    of 4, 5: result.idle += v
    else: result.system += v

proc readCpu(r: var Reading) =
  for line in readFileSafe("/proc/stat").splitLines:
    if line.startsWith("cpu "): r.cpuTotal = parseCpuLine(line)
    elif line.startsWith("cpu"): r.cpuCores.add parseCpuLine(line)

proc readMem(r: var Reading) =
  var swapFree: uint64
  for line in readFileSafe("/proc/meminfo").splitLines:
    let f = line.splitWhitespace
    if f.len < 2: continue
    let kb = parseBiggestUInt(f[1]).uint64 * 1024
    case f[0]
    of "MemTotal:": r.mem.total = kb
    of "MemAvailable:": r.mem.available = kb
    of "SwapTotal:": r.mem.swapTotal = kb
    of "SwapFree:": swapFree = kb
    else: discard
  r.mem.used = r.mem.total - min(r.mem.available, r.mem.total)
  r.mem.swapUsed = r.mem.swapTotal - min(swapFree, r.mem.swapTotal)

const realFs = ["ext2", "ext3", "ext4", "xfs", "btrfs", "f2fs", "zfs", "vfat",
                "exfat", "ntfs", "ntfs3", "fuseblk", "hfsplus", "bcachefs"]

proc readDisks(r: var Reading) =
  var seen = initHashSet[string]()
  for line in readFileSafe("/proc/mounts").splitLines:
    let f = line.splitWhitespace
    if f.len < 3: continue
    let (dev, mount, fs) = (f[0], f[1].replace("\\040", " "), f[2])
    # Containers often have an overlay root: show it so "/" is never missing.
    if fs notin realFs and not (fs == "overlay" and mount == "/"): continue
    if dev in seen or mount.startsWith("/snap/") or mount.startsWith("/boot/efi"): continue
    # Containers bind-mount single files (/etc/hostname, /etc/hosts, ...).
    if not dirExists(mount): continue
    seen.incl dev
    var st: Statvfs
    if statvfs(mount.cstring, st) != 0 or st.f_blocks == 0: continue
    let bs = st.f_frsize.uint64
    r.disks.add DiskReading(mount: mount, fsType: fs,
                            total: st.f_blocks.uint64 * bs, free: st.f_bavail.uint64 * bs)

proc readNet(r: var Reading) =
  # Count physical NICs only (those with a backing device in sysfs), so docker
  # bridges, veths and VPN tunnels don't double-count traffic. Inside a
  # container there are only virtual interfaces; then count all but loopback.
  var phys, virt: NetReading
  for line in readFileSafe("/proc/net/dev").splitLines:
    let colon = line.find(':')
    if colon < 0: continue
    let iface = line[0 ..< colon].strip
    let f = line[colon + 1 .. ^1].splitWhitespace
    if iface == "lo" or f.len < 9: continue
    let (rx, tx) = (parseBiggestUInt(f[0]).uint64, parseBiggestUInt(f[8]).uint64)
    if dirExists("/sys/class/net/" & iface & "/device"):
      phys.rxBytes += rx; phys.txBytes += tx
    else:
      virt.rxBytes += rx; virt.txBytes += tx
  r.net = if phys.rxBytes + phys.txBytes > 0: phys else: virt

proc readProcs(r: var Reading) =
  for kind, path in walkDir("/proc"):
    if kind != pcDir: continue
    let pidStr = path.extractFilename
    var pid: int
    if parseInt(pidStr, pid) != pidStr.len: continue
    inc r.procCount
    let stat = readFileSafe(path / "stat")
    # The command name is in parentheses and may itself contain ") ".
    let open = stat.find('(')
    let close = stat.rfind(')')
    if open < 0 or close < open: continue
    let f = stat[close + 2 .. ^1].splitWhitespace   # f[0] is field 3 (state)
    if f.len < 22: continue
    let ticks = parseBiggestUInt(f[11]).float + parseBiggestUInt(f[12]).float
    var p = ProcReading(pid: pid, ppid: parseInt(f[1]), name: stat[open + 1 ..< close],
                        cpuSeconds: ticks / clockTicks,
                        rssBytes: parseBiggestUInt(f[21]).uint64 * pageSize)
    # /proc/<pid>/io is readable only for one's own processes (or as root).
    # read_bytes / write_bytes count what reached the storage layer.
    for line in readFileSafe(path / "io").splitLines:
      if line.startsWith("read_bytes: "):
        p.readBytes = parseBiggestUInt(line[12 .. ^1]).uint64
        p.ioKnown = true
      elif line.startsWith("write_bytes: "):
        p.writeBytes = parseBiggestUInt(line[13 .. ^1]).uint64
    r.procs.add p

proc reading*(): Reading =
  readCpu(result)
  result.cpuFreqMHz = cpuFreqs(result.cpuCores.len)
  result.cpuTempC = cpuTemp()
  readMem(result)
  readDisks(result)
  readNet(result)
  result.gpus = readGpus()
  readProcs(result)
  let up = readFileSafe("/proc/uptime").splitWhitespace
  if up.len > 0: result.uptimeSec = parseFloat(up[0])
  var load: array[3, cdouble]
  if getloadavg(addr load[0], 3) == 3:
    result.loadAvg = @[load[0].float, load[1], load[2]]
