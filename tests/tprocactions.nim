## Process actions against throwaway child processes. Nothing outside this
## test is touched: every target is a process the test started itself.

import std/[os, osproc, strutils, unittest]
import ../src/loadline/procactions

# The test binary is its own target: run with --child it only sleeps. That
# is a windowless console program on every OS, with nothing taken from PATH.
if paramCount() == 1 and paramStr(1) == "--child":
  sleep 60_000
  quit 0

let childName = getAppFilename().extractFilename

proc spawn(): Process =
  result = startProcess(getAppFilename(), args = ["--child"])
  sleep 200   # let it start

proc gone(p: Process): bool =
  for _ in 0 ..< 60:
    if not p.running: return true
    sleep 50
  false

suite "process actions":
  test "the process list's name for a child":
    let p = spawn()
    defer: p.terminate(); p.close()
    check processName(p.processID) == childName

  test "refuses core processes and Loadline itself":
    check not requestQuit(1, "launchd", true).ok
    let me = requestQuit(getCurrentProcessId(), processName(getCurrentProcessId()), true)
    check not me.ok
    check "Loadline" in me.message

  test "refuses when the PID now belongs to another program":
    let p = spawn()
    defer: p.terminate(); p.close()
    let r = requestQuit(p.processID, "something-else", true)
    check not r.ok
    check "different program" in r.message
    check p.running

  test "force quit ends the process":
    let p = spawn()
    defer: p.close()
    check requestQuit(p.processID, processName(p.processID), true).ok
    check p.gone

  test "quit asks politely":
    let p = spawn()
    defer: p.close()
    let r = requestQuit(p.processID, processName(p.processID), false)
    when defined(windows):
      # A console program has no window to close: Quit says so, nothing dies.
      check not r.ok
      check "Force Quit" in r.message
      check p.running
      p.terminate()
    else:
      check r.ok       # SIGTERM
      check p.gone

  test "reveal shows the program file, or the app bundle around it":
    let p = spawn()
    defer: p.terminate(); p.close()
    let path = programPath(p.processID)
    check fileExists(path)
    check sameFile(path, getAppFilename())
    check revealTarget("/Applications/Safari.app/Contents/MacOS/Safari") == "/Applications/Safari.app"
    check revealTarget("/System/Applications/Utilities/Activity Monitor.app/Contents/MacOS/Activity Monitor") ==
          "/System/Applications/Utilities/Activity Monitor.app"
    check revealTarget("/usr/bin/sleep") == "/usr/bin/sleep"

  test "reveal refuses a PID that changed hands":
    let p = spawn()
    defer: p.terminate(); p.close()
    check "different program" in showProgramFile(p.processID, "something-else").message

  test "an exited process is reported as gone":
    let p = spawn()
    let (pid, name) = (p.processID, processName(p.processID))
    p.terminate()
    discard p.waitForExit()
    p.close()
    let r = requestQuit(pid, name, true)
    check not r.ok
    check "exited" in r.message
