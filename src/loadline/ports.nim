## Network sockets of running processes: the ports they have open (TCP ports
## they listen on and UDP ports they receive on) and their connections. Read
## only when the page asks for them.

when defined(nimony):
  {.feature: "v2".}

when defined(nimony): import compat, platform/nimony_posix
else: import std/[nativesockets, net, strutils]

type OpenPort* = object
  pid*: int
  protocol*: string   ## "TCP" or "UDP"
  port*: int
  address*: string    ## "" for all of the machine's addresses, or e.g. "localhost"

type
  SocketState* = enum
    ssNone = "", ssClosed = "Closed", ssListening = "Listening", ssConnecting = "Connecting",
    ssAccepting = "Accepting", ssConnected = "Connected", ssClosing = "Closing"

  ProcSocket* = object
    ## Remote port 0: not connected to anything.
    pid*: int
    protocol*: string          ## "TCP" or "UDP"
    address*, remote*: string  ## "" for all of the machine's addresses
    port*, remotePort*: int
    state*: SocketState        ## of TCP sockets

proc shownAddress*(address: openArray[uint8]): string =
  ## From the 4 or 16 bytes of an IP address, in network order.
  when defined(nimony):
    var address = @address
    var any = true
    for b in address: any = any and b == 0
    if any: return ""
    var text {.noinit.}: array[64, char]
    let family = if address.len == 4: AF_INET else: AF_INET6
    if inet_ntop(family, addr address[0], cast[cstring](addr text[0]), sizeof(text).int32) == nil: return ""
    result = textAt(addr text[0])
    if result == "127.0.0.1" or result == "::1": result = "localhost"
  else:
    var ip: IpAddress
    if address.len == 4:
      ip = IpAddress(family: IpAddressFamily.IPv4)
      for i, b in address: ip.address_v4[i] = b
      if ip == IPv4_any(): return ""
      if ip == IPv4_loopback(): return "localhost"
    else:
      ip = IpAddress(family: IpAddressFamily.IPv6)
      for i, b in address: ip.address_v6[i] = b
      if ip == IPv6_any(): return ""
      if ip == IPv6_loopback(): return "localhost"
    $ip

when not defined(nimony):   # for Linux, which isn't ported
  proc parseSocket*(line, protocol: string): tuple[inode: string, socket: ProcSocket] =
    ## A line of Linux's /proc/net/{tcp,udp}{,6}; the inode is "" if it has none.
    const states = [ssNone, ssConnected, ssConnecting, ssAccepting, ssClosing, ssClosing, ssClosing,
                    ssClosed, ssClosing, ssClosing, ssListening, ssClosing, ssAccepting]
    proc parseEnd(s: string): tuple[address: string, port: int] =
      let colon = s.find(':')
      if colon notin [8, 32]: raise newException(ValueError, "not an address")
      # 32-bit words of the address, each printed as a number of this machine.
      var address = newSeq[uint8](colon div 2)
      for i in 0 ..< colon div 8:
        var word = fromHex[uint32](s[i * 8 ..< i * 8 + 8])
        copyMem(addr address[i * 4], addr word, 4)
      (shownAddress(address), fromHex[uint16](s[colon + 1 .. ^1]).int)
    let f = line.splitWhitespace
    if f.len < 10: return
    try:
      let
        local = parseEnd(f[1])
        remote = parseEnd(f[2])
        state = fromHex[uint8](f[3]).int
      result = (f[9], ProcSocket(protocol: protocol, address: local.address, port: local.port,
                             remote: remote.address, remotePort: remote.port))
      if protocol == "TCP" and state <= states.high: result.socket.state = states[state]
    except ValueError: result = ("", ProcSocket())   # the header

when defined(macosx):
  type
    FdInfo* = object
      fd*: int32
      kind*: uint32
    Address = array[16, uint8]
    SocketFdInfo {.importc: "struct socket_fdinfo", header: "<libproc.h>".} = object
      kind {.importc: "psi.soi_kind".}: cint
      protocol {.importc: "psi.soi_protocol".}: cint
      tcpState {.importc: "psi.soi_proto.pri_tcp.tcpsi_state".}: cint
      # TCP's details start with the ones all internet sockets have.
      localPort {.importc: "psi.soi_proto.pri_in.insi_lport".}: cint
      remotePort {.importc: "psi.soi_proto.pri_in.insi_fport".}: cint
      versions {.importc: "psi.soi_proto.pri_in.insi_vflag".}: uint8
      local {.importc: "psi.soi_proto.pri_in.insi_laddr.ina_6.s6_addr".}: Address
      remote {.importc: "psi.soi_proto.pri_in.insi_faddr.ina_6.s6_addr".}: Address

  var
    PROC_PIDLISTFDS {.importc, header: "<libproc.h>".}: cint
    PROC_PIDFDSOCKETINFO {.importc, header: "<libproc.h>".}: cint
    PROX_FDTYPE_SOCKET {.importc, header: "<libproc.h>".}: uint32
    SOCKINFO_IN {.importc, header: "<libproc.h>".}: cint
    SOCKINFO_TCP {.importc, header: "<libproc.h>".}: cint
    INI_IPV6 {.importc, header: "<libproc.h>".}: uint8
    IPPROTO_UDP {.importc, header: "<netinet/in.h>".}: cint

  proc proc_pidinfo(pid, flavor: cint; arg: uint64; buffer: pointer; size: cint): cint {.
    importc, header: "<libproc.h>".}
  proc proc_pidfdinfo(pid, fd, flavor: cint; buffer: pointer; size: cint): cint {.
    importc, header: "<libproc.h>".}

  # By TSI_S_ number.
  const states = [ssClosed, ssListening, ssConnecting, ssAccepting, ssConnected, ssClosing,
                  ssClosing, ssClosing, ssClosing, ssClosing, ssClosing]

  proc fileDescriptors*(pid: int; fds: var seq[FdInfo]): int =
    ## Fills `fds`, which can be reused, and returns how many it now holds.
    if fds.len == 0: fds.setLen 1024
    while true:
      let size = fds.len * sizeof(FdInfo)
      let used = proc_pidinfo(pid.cint, PROC_PIDLISTFDS, 0, addr fds[0], size.cint).int
      if used < size: return max(0, used) div sizeof(FdInfo)
      fds.setLen fds.len * 2   # full, so there may be more

  proc readSockets(pids: openArray[int]): seq[ProcSocket] =
    result = @[]
    var fds: seq[FdInfo] = @[]
    for pid in pids:
      for i in 0 ..< fileDescriptors(pid, fds):
        if fds[i].kind != PROX_FDTYPE_SOCKET: continue
        var s {.noinit.}: SocketFdInfo
        if proc_pidfdinfo(pid.cint, fds[i].fd, PROC_PIDFDSOCKETINFO, addr s,
                          sizeof(SocketFdInfo).cint) != sizeof(SocketFdInfo): continue
        let tcp = s.kind == SOCKINFO_TCP
        if not tcp and not (s.kind == SOCKINFO_IN and s.protocol == IPPROTO_UDP): continue
        let state = s.tcpState.int
        let version6 = (s.versions and INI_IPV6) != 0
        proc shown(field: pointer): string {.closure.} =
          var a {.noinit.}: Address
          copyMem(addr a, field, sizeof(a))
          if version6: shownAddress(a) else: shownAddress(a.toOpenArray(12, 15))
        result.add ProcSocket(pid: pid, protocol: if tcp: "TCP" else: "UDP",
          address: shown(addr s.local), port: ntohs(s.localPort.uint16).int,
          remote: shown(addr s.remote), remotePort: ntohs(s.remotePort.uint16).int,
          state: if tcp and state >= 0 and state < states.len: states[state] else: ssNone)

elif defined(linux):
  import std/[os, tables]

  proc readSockets(pids: openArray[int]): seq[ProcSocket] =
    ## Other users' processes don't show their sockets, except to root.
    var sockets: Table[string, ProcSocket]   # by what their file descriptors link to
    for (file, protocol) in {"tcp": "TCP", "tcp6": "TCP", "udp": "UDP", "udp6": "UDP"}:
      try:
        for line in lines("/proc/net/" & file):
          let (inode, socket) = parseSocket(line, protocol)
          if inode.len > 0: sockets["socket:[" & inode & "]"] = socket
      except IOError: discard   # no IPv6
    if sockets.len == 0: return
    for pid in pids:
      for _, fd in walkDir("/proc/" & $pid & "/fd"):
        try:
          let target = expandSymlink(fd)
          if target in sockets:
            result.add sockets[target]
            result[^1].pid = pid
        except OSError: discard   # closed meanwhile

elif defined(windows):
  import std/[sets, sequtils]

  const
    inet = 2'u32
    inet6 = 23'u32
    allTcp = 5'i32         # TCP_TABLE_OWNER_PID_ALL
    allUdp = 1'i32         # UDP_TABLE_OWNER_PID
    tooSmall = 122'u32     # ERROR_INSUFFICIENT_BUFFER
    # By MIB_TCP_STATE number.
    states = [ssNone, ssClosed, ssListening, ssConnecting, ssAccepting, ssConnected, ssClosing,
              ssClosing, ssClosing, ssClosing, ssClosing, ssClosing, ssClosed]

  type
    GetTable = proc (table: pointer; size: ptr uint32; order: int32; family: uint32;
                     class: int32; reserved: uint32): uint32 {.stdcall, raises: [].}
    Layout = tuple
      ## Where a row has its fields, in 32-bit words; -1 for ones it hasn't.
      get: GetTable
      class: int32
      protocol: string
      family: uint32
      width, state, address, port, remote, remotePort, pid: int

  proc GetExtendedTcpTable(table: pointer; size: ptr uint32; order: int32; family: uint32;
    class: int32; reserved: uint32): uint32 {.stdcall, dynlib: "iphlpapi", importc, raises: [].}
  proc GetExtendedUdpTable(table: pointer; size: ptr uint32; order: int32; family: uint32;
    class: int32; reserved: uint32): uint32 {.stdcall, dynlib: "iphlpapi", importc, raises: [].}

  proc readTable(get: GetTable; family: uint32; class: int32): seq[uint32] =
    ## The number of rows, then the rows: all of their fields are 32 bits wide.
    var size = 65536'u32
    for _ in 0 ..< 5:   # it can grow between two calls
      result = newSeq[uint32](size.int div 4 + 1)
      size = uint32(result.len * 4)
      let status = get(addr result[0], addr size, 0, family, class, 0)
      if status == 0: return
      if status != tooSmall: break
    result = @[0'u32]

  proc addressAt(table: seq[uint32]; at: int; family: uint32): string =
    var bytes = newSeq[uint8](if family == inet: 4 else: 16)
    copyMem(addr bytes[0], unsafeAddr table[at], bytes.len)
    shownAddress(bytes)

  proc portAt(table: seq[uint32]; at: int): int = ntohs(uint16(table[at] and 0xFFFF)).int

  proc readSockets(pids: openArray[int]): seq[ProcSocket] =
    let wanted = pids.toSeq.toHashSet
    let layouts: array[4, Layout] = [
      (GetTable(GetExtendedTcpTable), allTcp, "TCP", inet, 6, 0, 1, 2, 3, 4, 5),
      (GetTable(GetExtendedTcpTable), allTcp, "TCP", inet6, 14, 12, 0, 5, 6, 11, 13),
      (GetTable(GetExtendedUdpTable), allUdp, "UDP", inet, 3, -1, 0, 1, -1, -1, 2),
      (GetTable(GetExtendedUdpTable), allUdp, "UDP", inet6, 7, -1, 0, 5, -1, -1, 6)]
    for t in layouts:
      let table = readTable(t.get, t.family, t.class)
      for i in 0 ..< table[0].int:
        let row = 1 + i * t.width
        if table[row + t.pid].int notin wanted: continue
        var s = ProcSocket(pid: table[row + t.pid].int, protocol: t.protocol,
                       address: table.addressAt(row + t.address, t.family),
                           port: table.portAt(row + t.port))
        if t.state >= 0:
          let state = table[row + t.state].int
          if state in 0 .. states.high: s.state = states[state]
          # A listening socket's remote port is undefined.
          if s.state != ssListening:
            s.remote = table.addressAt(row + t.remote, t.family)
            s.remotePort = table.portAt(row + t.remotePort)
        result.add s

proc openPorts*(pids: openArray[int]): seq[OpenPort] =
  result = @[]
  for s in readSockets(pids):
    let open = if s.protocol == "TCP": s.state == ssListening else: s.remotePort == 0
    if not open or s.port == 0: continue
    let port = OpenPort(pid: s.pid, protocol: s.protocol, port: s.port, address: s.address)
    # Programs often open a port once for IPv4 and once for IPv6. A process's
    # ports are next to each other here, except on Windows.
    if port notin result: result.add port

proc connections*(pid: int): seq[ProcSocket] =
  ## Its sockets that have another end.
  result = @[]
  for s in readSockets([pid]):
    if s.remotePort != 0: result.add s
