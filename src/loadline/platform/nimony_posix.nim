## What the app uses from Nim 2's std/posix, std/termios, std/net and system for
## Nimony, whose standard library doesn't have it, under the same names where
## there is one. The terminal part also works on Linux.

{.feature: "v2".}

const
  termiosHeader = "<termios.h>"
  selectHeader = "<sys/select.h>"

type
  Cflag* = (when defined(macosx): culong else: cuint)
  Termios* {.importc: "struct termios", header: termiosHeader.} = object
    c_lflag*: Cflag
    c_cc*: array[(when defined(macosx): 20 else: 32), char]

  Time* = clong
  Suseconds* = (when defined(macosx): cint else: clong)
  Timeval* {.importc: "struct timeval", header: "<sys/time.h>".} = object
    tv_sec*: Time
    tv_usec*: Suseconds
  TFdSet* {.importc: "fd_set", header: selectHeader.} = object

var
  ICANON* {.importc, header: termiosHeader.}: Cflag
  ECHO* {.importc, header: termiosHeader.}: Cflag
  VMIN* {.importc, header: termiosHeader.}: cint
  VTIME* {.importc, header: termiosHeader.}: cint
  TCSAFLUSH* {.importc, header: termiosHeader.}: cint
  SIGINT {.importc, header: "<signal.h>".}: cint

const STDIN_FILENO* = 0.cint

proc tcGetAttr*(fd: cint; t: ptr Termios): cint {.importc: "tcgetattr", header: termiosHeader.}
proc tcSetAttr*(fd, action: cint; t: ptr Termios): cint {.importc: "tcsetattr", header: termiosHeader.}
proc fdZero(s: ptr TFdSet) {.importc: "FD_ZERO", header: selectHeader.}
proc fdSet(fd: cint; s: ptr TFdSet) {.importc: "FD_SET", header: selectHeader.}
proc select*(n: cint; readable, writable, failed: ptr TFdSet; timeout: ptr Timeval): cint {.
  importc, header: selectHeader.}
proc read*(fd: cint; buf: pointer; n: int): int {.importc, header: "<unistd.h>".}

proc FD_ZERO*(s: var TFdSet) = fdZero(addr s)
proc FD_SET*(fd: cint; s: var TFdSet) = fdSet(fd, addr s)

type Handler = proc (sig: cint) {.noconv.}
proc signal(sig: cint; handler: Handler): pointer {.importc, header: "<signal.h>".}

var hook: proc () {.noconv.} = nil

proc onInterrupt(sig: cint) {.noconv.} =
  if hook != nil: hook()

proc setControlCHook*(handler: proc () {.noconv.}) =
  hook = handler
  discard signal(SIGINT, onInterrupt)

# ------------------------------------------------------------------ users and processes

type
  Pid* = cint
  Uid* = cuint
  Gid* = cuint
  Passwd* {.importc: "struct passwd", header: "<pwd.h>".} = object
    pw_name*, pw_dir*: cstring
    pw_uid*: Uid
    pw_gid*: Gid

var
  SIGTERM* {.importc, header: "<signal.h>".}: cint
  SIGKILL* {.importc, header: "<signal.h>".}: cint
  EPERM* {.importc, header: "<errno.h>".}: cint
  ESRCH* {.importc, header: "<errno.h>".}: cint
  errno* {.importc, header: "<errno.h>".}: cint

proc getpwuid*(uid: Uid): ptr Passwd {.importc, header: "<pwd.h>".}
proc getuid*(): Uid {.importc, header: "<unistd.h>".}
proc geteuid*(): Uid {.importc, header: "<unistd.h>".}
proc getegid*(): Gid {.importc, header: "<unistd.h>".}
proc seteuid*(uid: Uid): cint {.importc, header: "<unistd.h>".}
proc setegid*(gid: Gid): cint {.importc, header: "<unistd.h>".}
proc kill*(pid: Pid; sig: cint): cint {.importc, header: "<signal.h>".}
proc strerror*(err: cint): cstring {.importc, header: "<string.h>".}
proc getpid(): Pid {.importc, header: "<unistd.h>".}

proc isAdmin*(): bool = geteuid() == 0
proc getCurrentProcessId*(): int = getpid().int

# ------------------------------------------------------------------ sockets

type
  SaFamily* {.importc: "sa_family_t", header: "<sys/socket.h>".} = uint8
  InAddr* {.importc: "struct in_addr", header: "<netinet/in.h>".} = object
  In6Addr* {.importc: "struct in6_addr", header: "<netinet/in.h>".} = object
  SockAddr* {.importc: "struct sockaddr", header: "<sys/socket.h>".} = object
    sa_family*: SaFamily
  Sockaddr_in* {.importc: "struct sockaddr_in", header: "<netinet/in.h>".} = object
    sin_family*: SaFamily
    sin_port*: uint16
    sin_addr*: InAddr
  Sockaddr_in6* {.importc: "struct sockaddr_in6", header: "<netinet/in.h>".} = object
    sin6_family*: SaFamily
    sin6_port*: uint16
    sin6_addr*: In6Addr

  Pollfd {.importc: "struct pollfd", header: "<poll.h>".} = object
    fd: cint
    events, revents: cshort

var
  AF_INET* {.importc, header: "<sys/socket.h>".}: cint
  AF_INET6* {.importc, header: "<sys/socket.h>".}: cint
  SOCK_STREAM {.importc, header: "<sys/socket.h>".}: cint
  SOL_SOCKET {.importc, header: "<sys/socket.h>".}: cint
  SO_ERROR {.importc, header: "<sys/socket.h>".}: cint
  SO_REUSEADDR {.importc, header: "<sys/socket.h>".}: cint
  SO_NOSIGPIPE {.importc, header: "<sys/socket.h>".}: cint
  SO_RCVTIMEO {.importc, header: "<sys/socket.h>".}: cint
  SO_SNDTIMEO {.importc, header: "<sys/socket.h>".}: cint
  F_SETFL {.importc, header: "<fcntl.h>".}: cint
  F_SETFD {.importc, header: "<fcntl.h>".}: cint
  FD_CLOEXEC {.importc, header: "<fcntl.h>".}: cint
  O_NONBLOCK {.importc, header: "<fcntl.h>".}: cint
  EINPROGRESS {.importc, header: "<errno.h>".}: cint
  POLLIN {.importc, header: "<poll.h>".}: cshort
  POLLOUT {.importc, header: "<poll.h>".}: cshort

proc inet_ntop*(family: cint; address: pointer; text: cstring; size: int32): pointer {.
  importc, header: "<arpa/inet.h>".}
proc inet_pton(family: cint; text: cstring; address: pointer): cint {.importc, header: "<arpa/inet.h>".}
proc IN6_IS_ADDR_LINKLOCAL*(a: ptr In6Addr): cint {.importc, header: "<netinet/in.h>".}
proc ntohs*(x: uint16): uint16 {.importc, header: "<arpa/inet.h>".}
proc htons(x: uint16): uint16 {.importc, header: "<arpa/inet.h>".}
proc socket(family, kind, protocol: cint): cint {.importc, header: "<sys/socket.h>".}
proc connect(fd: cint; address: pointer; size: uint32): cint {.importc, header: "<sys/socket.h>".}
proc bindC(fd: cint; address: pointer; size: uint32): cint {.importc: "bind", header: "<sys/socket.h>".}
proc listen(fd, backlog: cint): cint {.importc, header: "<sys/socket.h>".}
proc accept(fd: cint; address, size: pointer): cint {.importc, header: "<sys/socket.h>".}
proc recv(fd: cint; buf: pointer; size: csize_t; flags: cint): int {.importc, header: "<sys/socket.h>".}
proc send(fd: cint; buf: pointer; size: csize_t; flags: cint): int {.importc, header: "<sys/socket.h>".}
proc setsockopt(fd, level, option: cint; value: pointer; size: uint32): cint {.
  importc, header: "<sys/socket.h>".}
proc getsockopt(fd, level, option: cint; value: pointer; size: ptr uint32): cint {.
  importc, header: "<sys/socket.h>".}
proc fcntl(fd, command, flags: cint): cint {.importc, header: "<fcntl.h>".}
proc poll(fds: ptr Pollfd; n: cuint; timeout: cint): cint {.importc, header: "<poll.h>".}
proc close*(fd: cint): cint {.importc, header: "<unistd.h>".}

type UseAddress = proc (fd: cint; address: pointer; size: uint32): cint {.nimcall.}
proc connectTo(fd: cint; address: pointer; size: uint32): cint {.nimcall.} = connect(fd, address, size)
proc bindTo(fd: cint; address: pointer; size: uint32): cint {.nimcall.} = bindC(fd, address, size)

proc withAddress(host: string; port: int; use: UseAddress; fd: cint): cint =
  ## Calls `use` with the socket address of a numeric host; -1 if it isn't one.
  var host = host
  if ':' in host:
    var a = default(Sockaddr_in6)
    zeroMem(addr a, sizeof(a))
    a.sin6_family = AF_INET6.SaFamily
    a.sin6_port = htons(port.uint16)
    if inet_pton(AF_INET6, host.toCString, addr a.sin6_addr) != 1: return -1
    use(fd, addr a, sizeof(a).uint32)
  else:
    var a = default(Sockaddr_in)
    zeroMem(addr a, sizeof(a))
    a.sin_family = AF_INET.SaFamily
    a.sin_port = htons(port.uint16)
    if inet_pton(AF_INET, host.toCString, addr a.sin_addr) != 1: return -1
    use(fd, addr a, sizeof(a).uint32)

proc newTcpSocket(host: string): cint =
  result = socket(if ':' in host: AF_INET6 else: AF_INET, SOCK_STREAM, 0)
  # Not passed on to the programs we start.
  if result >= 0: discard fcntl(result, F_SETFD, FD_CLOEXEC)

proc waitFor(fd: cint; events: cshort; ms: int): bool =
  var p = default(Pollfd)
  p.fd = fd
  p.events = events
  poll(addr p, 1, ms.cint) > 0

proc canConnect*(host: string; port, ms: int): bool =
  ## Whether a TCP connection to a numeric address opens within `ms`.
  let fd = newTcpSocket(host)
  if fd < 0: return false
  result = false
  discard fcntl(fd, F_SETFL, O_NONBLOCK)
  let status = withAddress(host, port, connectTo, fd)
  if status == 0: result = true
  elif errno == EINPROGRESS and waitFor(fd, POLLOUT, ms):
    var err: cint = -1
    var size = sizeof(err).uint32
    result = getsockopt(fd, SOL_SOCKET, SO_ERROR, addr err, addr size) == 0 and err == 0
  discard close(fd)

proc listenOn*(host: string; port: int): cint =
  ## A listening socket, or -1, with the reason in `errno` (0: `host` isn't a
  ## numeric address).
  result = newTcpSocket(host)
  if result < 0: return
  var on: cint = 1
  discard setsockopt(result, SOL_SOCKET, SO_REUSEADDR, addr on, sizeof(on).uint32)
  errno = 0
  let status = withAddress(host, port, bindTo, result)
  if status != 0 or listen(result, 16) != 0:
    let err = errno
    discard close(result)
    errno = err
    result = -1

proc acceptWithin*(server: cint; ms: int): cint =
  ## The next connection, or -1 if there is none within `ms`.
  if not waitFor(server, POLLIN, ms): return -1
  result = accept(server, nil, nil)
  if result < 0: return
  discard fcntl(result, F_SETFD, FD_CLOEXEC)
  # A client that stalls must not hold up the others for long.
  var limit = default(Timeval)
  limit.tv_sec = 2
  var on: cint = 1
  discard setsockopt(result, SOL_SOCKET, SO_RCVTIMEO, addr limit, sizeof(limit).uint32)
  discard setsockopt(result, SOL_SOCKET, SO_SNDTIMEO, addr limit, sizeof(limit).uint32)
  when defined(macosx): discard setsockopt(result, SOL_SOCKET, SO_NOSIGPIPE, addr on, sizeof(on).uint32)

proc receive*(fd: cint; buf: pointer; size: int): int = recv(fd, buf, size.csize_t, 0)

proc sendAll*(fd: cint; text: string) =
  var text = text
  var sent = 0
  while sent < text.len:
    let n = send(fd, cast[pointer](cast[uint](text.toCString) + sent.uint), csize_t(text.len - sent), 0)
    if n <= 0: return
    sent += n
