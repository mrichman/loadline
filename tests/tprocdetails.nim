## Process details, checked against this process and a child it starts.

import std/[net, os, osproc, sequtils, strutils, times, unittest]
import ../src/loadline/[procactions, procdetails]

if paramCount() >= 1 and paramStr(1) == "--child":
  sleep 60_000
  quit 0

suite "process details":
  let
    me = getCurrentProcessId()
    name = processName(me)

  test "of this process":
    let file = getTempDir() / "loadline details test.txt"
    let f = open(file, fmWrite)
    defer: f.close(); removeFile(file)
    let server = newSocket()
    defer: server.close()
    server.bindAddr(Port(0), "127.0.0.1")
    server.listen()
    let client = newSocket()
    defer: client.close()
    let port = server.getLocalAddr[1]
    client.connect("127.0.0.1", port)

    let d = readDetails(me, name)
    check d.found
    check d.path.extractFilename == getAppFilename().extractFilename
    check name in d.command
    check d.user.len > 0
    check d.threads >= 1
    check d.descriptors > 0
    check abs(d.started / 1000 - epochTime()) < 3600
    check d.ports.anyIt(it.port == port.int and it.protocol == "TCP")
    check d.connections.anyIt(it.remotePort == port.int and it.remote == "localhost" and
                              it.state == ssConnected)
    when not defined(windows):
      check d.files.anyIt(it.extractFilename == file.extractFilename)
      check sameFile(d.folder, getCurrentDir())

  test "the start time is a child's own":
    let before = epochTime()
    let p = startProcess(getAppFilename(), args = ["--child"])
    defer: p.terminate(); p.close()
    sleep 200
    let d = readDetails(p.processID, processName(p.processID))
    check d.found
    check d.started / 1000 > before - 2   # Linux knows the boot time to the second
    check d.started / 1000 < epochTime() + 2

  test "a PID that changed hands or doesn't exist":
    check not readDetails(me, "something-else").found
    check not readDetails(999_999_999, "x").found
