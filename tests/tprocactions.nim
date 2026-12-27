## Process actions against throwaway child processes. Nothing outside this
## test is touched: every target is a process the test started itself.

import std/[os, osproc, strutils, unittest]
import ../src/loadline/[cmdline, procactions]
when not defined(windows):
  import std/sequtils
  import ../src/loadline/[procname, sysinfo]

# The test binary is its own target: run with --child it only sleeps. That
# is a windowless console program on every OS, with nothing taken from PATH.
if paramCount() >= 1 and paramStr(1) == "--child":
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

suite "command lines":
  test "of a child, with an argument that needs quoting":
    let p = startProcess(getAppFilename(), args = ["--child", "two words", "café"])
    defer: p.terminate(); p.close()
    sleep 200
    let lines = commandLines([p.processID, 999_999_999])
    check lines.len == 2
    check childName in lines[0]
    check " --child " in lines[0]
    check (if defined(windows): "\"two words\"" else: "'two words'") in lines[0]
    check "café" in lines[0]
    check lines[1] == ""   # no such process

  test "bytes that aren't UTF-8 are replaced":
    check validUtf8("a\xFFb\xC3") == "a?b?"
    check validUtf8("café …") == "café …"

  when defined(macosx):
    test "the environment is never included":
      let data = "\x02\0\0\0/bin/x\0\0\0\0x\0-v\0SECRET=1\0"
      check parseProcArgs(data) == @["x", "-v"]
      check parseProcArgs("\x09\0\0\0/bin/x\0x\0") == @["x"]
      check parseProcArgs("").len == 0

suite "process actions":
  test "the process list's name for a child":
    let p = spawn()
    defer: p.terminate(); p.close()
    check processName(p.processID) == childName

  when not defined(windows):
    test "names the kernel cuts short are completed from the program's path":
      const cut = "Google Chrome Helper (Aperitif "
      check completeName(cut, 31, "/x/Google Chrome Helper (Aperitif Renderer)") ==
        "Google Chrome Helper (Aperitif Renderer)"
      check completeName("short", 15, "/x/short-but-longer") == "short"      # wasn't cut
      check completeName("fifteen-letters", 15, "/bin/python3", "/x/other") == "fifteen-letters"
      check completeName("fifteen-letters", 15, "/bin/sh", "/x/fifteen-letters-and-more") ==
        "fifteen-letters-and-more"

    test "a long name is complete, and the same in the list and for actions":
      let exe = getTempDir() / "loadline test program (a really long name) " & $getCurrentProcessId()
      copyFileWithPermissions(getAppFilename(), exe)
      defer: removeFile(exe)
      let p = startProcess(exe, args = ["--child"])
      defer: p.close()
      sleep 200
      check processName(p.processID) == exe.extractFilename
      var sampler: Sampler
      check sampler.sample(topN = high(int)).procs.anyIt(it.pid == p.processID and it.name == exe.extractFilename)
      check requestQuit(p.processID, exe.extractFilename, true).ok
      check p.gone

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
