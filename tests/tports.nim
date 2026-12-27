## Open ports, checked with sockets this test opens itself.

import std/[nativesockets, net, os, sequtils, unittest]
import ../src/loadline/ports

suite "open ports":
  let me = getCurrentProcessId()

  test "a listening TCP port and a bound UDP port are found":
    let tcp = newSocket()
    defer: tcp.close()
    tcp.bindAddr(Port(0), "127.0.0.1")
    tcp.listen()
    let udp = newSocket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    defer: udp.close()
    udp.bindAddr(Port(0))
    let
      tcpPort = tcp.getLocalAddr[1].int
      udpPort = udp.getLocalAddr[1].int
      found = openPorts([me])
    check OpenPort(pid: me, protocol: "TCP", port: tcpPort, address: "localhost") in found
    check OpenPort(pid: me, protocol: "UDP", port: udpPort, address: "") in found
    check found.allIt(it.pid == me)

    # The client's end of a connection isn't an open port.
    let client = newSocket()
    defer: client.close()
    client.connect("127.0.0.1", Port(tcpPort))
    let clientPort = client.getLocalAddr[1].int
    check not openPorts([me]).anyIt(it.protocol == "TCP" and it.port == clientPort)
    # It's a connection instead, to the port that was opened.
    let own = connections(me).filterIt(it.port == clientPort)
    check own.len == 1
    check own[0].remote == "localhost" and own[0].remotePort == tcpPort
    check own[0].state == ssConnected

  test "IPv6":
    let s = newSocket(AF_INET6, SOCK_STREAM, IPPROTO_TCP)
    defer: s.close()
    var bound = true
    try: s.bindAddr(Port(0), "::1")
    except OSError: bound = false   # e.g. a container without IPv6
    if bound:
      s.listen()
      let port = s.getLocalAddr[1].int
      check OpenPort(pid: me, protocol: "TCP", port: port, address: "localhost") in openPorts([me])
    else: skip()

  test "closed ports and processes that don't exist":
    let s = newSocket()
    s.bindAddr(Port(0), "127.0.0.1")
    s.listen()
    let port = s.getLocalAddr[1].int
    s.close()
    check not openPorts([me]).anyIt(it.port == port)
    check openPorts([999_999_999]).len == 0

  test "a line of Linux's socket table":
    const line = "  0: 0100007F:1F90 0200007F:C350 01 00000000:00000000 00:00000000 00000000  1000 0 12345 1 0"
    let (inode, s) = parseSocket(line, "TCP")
    check inode == "12345"
    check s == ProcSocket(protocol: "TCP", address: "localhost", port: 8080, remote: "127.0.0.2",
                          remotePort: 50000, state: ssConnected)
    check parseSocket("  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid", "TCP").inode == ""

  test "addresses":
    check shownAddress([0'u8, 0, 0, 0]) == ""
    check shownAddress([127'u8, 0, 0, 1]) == "localhost"
    check shownAddress([192'u8, 168, 1, 20]) == "192.168.1.20"
    var six: array[16, uint8]
    check shownAddress(six) == ""
    six[15] = 1
    check shownAddress(six) == "localhost"
