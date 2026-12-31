## Acting on a process from the process table: quit, force quit, and show its
## program file in Finder / Explorer / the file manager.
##
## The page sends the name it showed along with the PID, and nothing happens
## unless that PID still has that name: PIDs are reused, and the process the
## user clicked may have exited before they confirmed.

when defined(nimony):
  {.feature: "v2".}

import std/[os, strutils]
when not defined(windows):
  import procname
  export processName, programPath

type
  ActionResult* = object
    ok*: bool
    message*: string    ## why it failed, in words for the user; "" on success

proc revealTarget*(path: string): string =
  ## What to select in the file browser: a program inside a macOS app bundle
  ## is shown as the app ("/Applications/Safari.app"), anything else as itself.
  let i = path.find(".app/Contents/")
  if i >= 0: path[0 ..< i + 4] else: path

proc fail(msg: string): ActionResult = ActionResult(ok: false, message: msg)
proc success(): ActionResult = ActionResult(ok: true)

# ------------------------------------------------------------------ per OS

when defined(macosx):
  {.passL: "-framework AppKit".}
  import std/options
  when defined(nimony): import platform/nimony_posix as posix
  else: import std/posix
  import platform/objc
  proc askToQuit(pid: int): Option[bool] =
    ## Asks a GUI app to quit the way the Dock does (an Apple Event), so it can
    ## offer to save documents. False when the app refused, none when the
    ## process isn't an app.
    const activationPolicyProhibited = 2
    result = none[bool]()
    autoreleasePool:
      let app = objcClass("NSRunningApplication").get(
        "runningApplicationWithProcessIdentifier:", pid.cint)
      if not app.isNil and app.send(int, "activationPolicy") != activationPolicyProhibited:
        result = some app.send(bool, "terminate")

  proc revealInFinder(path: string) =
    ## Opens a Finder window with the file selected.
    autoreleasePool:
      let url = objcClass("NSURL").get("fileURLWithPath:", nsString(path))
      let urls = objcClass("NSArray").get("arrayWithObject:", url)
      objcClass("NSWorkspace").get("sharedWorkspace")
        .call("activateFileViewerSelectingURLs:", urls)

elif defined(linux):
  import std/[osproc, posix]

elif defined(windows):
  import std/widestrs
  type Hwnd = pointer
  proc OpenProcess(access: uint32; inherit: int32; pid: uint32): pointer {.stdcall, dynlib: "kernel32", importc.}
  proc GetExitCodeProcess(h: pointer; code: ptr uint32): int32 {.stdcall, dynlib: "kernel32", importc.}
  proc CloseHandle(h: pointer): int32 {.stdcall, dynlib: "kernel32", importc.}
  proc TerminateProcess(h: pointer; code: uint32): int32 {.stdcall, dynlib: "kernel32", importc.}
  proc GetLastError(): uint32 {.stdcall, dynlib: "kernel32", importc.}
  proc QueryFullProcessImageNameW(h: pointer; flags: uint32; buf: WideCString;
                                  size: ptr uint32): int32 {.stdcall, dynlib: "kernel32", importc.}
  proc EnumWindows(cb: proc (h: Hwnd; lp: int): int32 {.stdcall.}; lp: int): int32 {.stdcall, dynlib: "user32", importc.}
  proc GetWindowThreadProcessId(h: Hwnd; pid: ptr uint32): uint32 {.stdcall, dynlib: "user32", importc.}
  proc IsWindowVisible(h: Hwnd): int32 {.stdcall, dynlib: "user32", importc.}
  proc GetWindow(h: Hwnd; cmd: uint32): Hwnd {.stdcall, dynlib: "user32", importc.}
  proc PostMessageW(h: Hwnd; msg: uint32; wp, lp: int): int32 {.stdcall, dynlib: "user32", importc.}
  proc ILCreateFromPathW(path: WideCString): pointer {.stdcall, dynlib: "shell32", importc.}
  proc ILFree(p: pointer) {.stdcall, dynlib: "shell32", importc.}
  proc SHOpenFolderAndSelectItems(folder: pointer; n: uint32; items: pointer;
                                  flags: uint32): int32 {.stdcall, dynlib: "shell32", importc.}
  proc CoInitializeEx(reserved: pointer; model: uint32): int32 {.stdcall, dynlib: "ole32", importc.}
  const
    PROCESS_TERMINATE = 0x0001'u32
    PROCESS_QUERY_LIMITED_INFORMATION = 0x1000'u32
    ERROR_ACCESS_DENIED = 5'u32
    GW_OWNER = 4'u32
    WM_CLOSE = 0x0010'u32
    STILL_ACTIVE = 259'u32

  proc programPath*(pid: int): string =
    let h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid.uint32)
    if h == nil: return ""
    defer: discard CloseHandle(h)
    # An exited process stays openable while anyone still holds a handle to it.
    var code: uint32
    if GetExitCodeProcess(h, addr code) == 0 or code != STILL_ACTIVE: return ""
    var buf = newWideCString("", 1024)
    var size = 1024'u32
    if QueryFullProcessImageNameW(h, 0, buf, addr size) != 0: result = $buf

  proc processName*(pid: int): string =
    # The process list shows the exe's file name (PROCESSENTRY32W.szExeFile).
    programPath(pid).extractFilename

  var closeTarget: uint32   # EnumWindows' callback can't capture
  var closedWindows: int
  proc closeIfOwned(h: Hwnd; lp: int): int32 {.stdcall.} =
    var owner: uint32
    discard GetWindowThreadProcessId(h, addr owner)
    # Visible top-level windows only, as the taskbar would show them.
    if owner == closeTarget and IsWindowVisible(h) != 0 and GetWindow(h, GW_OWNER) == nil:
      if PostMessageW(h, WM_CLOSE, 0, 0) != 0: inc closedWindows
    1

# ------------------------------------------------------------------ actions

proc check(pid: int; name: string): ActionResult =
  ## Refuses PIDs that must not be touched and ones that no longer match.
  if pid <= 1 or (defined(windows) and pid == 4):
    return fail("That is a core system process.")
  if pid == getCurrentProcessId():
    return fail("To quit Loadline, use Quit in the menu.")
  let now = processName(pid)
  if now.len == 0:
    return fail("The process has already exited, or you aren't allowed to see it.")
  if now != name:
    return fail("PID " & $pid & " now belongs to a different program (" & now & ").")
  success()

proc requestQuit*(pid: int; name: string; force: bool): ActionResult =
  ## Quit asks the process to exit (it may save its work or decline); Force
  ## Quit ends it at once.
  result = check(pid, name)
  if not result.ok: return
  when defined(windows):
    if force:
      let h = OpenProcess(PROCESS_TERMINATE, 0, pid.uint32)
      if h == nil or TerminateProcess(h, 1) == 0:
        let err = GetLastError()
        if h != nil: discard CloseHandle(h)
        return fail(if err == ERROR_ACCESS_DENIED: "Windows needs administrator rights to end it."
                    else: "Windows couldn't end it (error " & $err & ").")
      discard CloseHandle(h)
    else:
      closeTarget = pid.uint32
      closedWindows = 0
      discard EnumWindows(closeIfOwned, 0)
      if closedWindows == 0:
        return fail("It has no window to close. Use Force Quit to end it.")
  else:
    when defined(macosx):
      if not force:
        let quit = askToQuit(pid)
        if quit == some(true): return success()   # the app quits itself, perhaps after asking to save
        if quit == some(false): return fail("The app declined to quit. Use Force Quit to end it.")
        # Not an app: send SIGTERM below.
    if kill(Pid(pid), if force: SIGKILL else: SIGTERM) != 0:
      let err = errno
      return fail(if err == EPERM: "You don't have permission: it belongs to another user or the system."
                  elif err == ESRCH: "The process has already exited."
                  else: "The system refused: " & $strerror(err) & ".")

proc showProgramFile*(pid: int; name: string): ActionResult =
  ## Shows the program file in the system's file browser.
  let now = processName(pid)
  if now.len == 0:
    return fail("The process has already exited, or you aren't allowed to see it.")
  if now != name:
    return fail("PID " & $pid & " now belongs to a different program (" & now & ").")
  let path = revealTarget(programPath(pid))
  if path.len == 0 or not (fileExists(path) or dirExists(path)):
    return fail("Its program file can't be found or isn't readable.")
  when defined(macosx):
    revealInFinder(path)
  elif defined(windows):
    discard CoInitializeEx(nil, 2)   # COINIT_APARTMENTTHREADED; already done by WebView2
    let item = ILCreateFromPathW(newWideCString(path))
    if item == nil: return fail("Explorer couldn't open " & path & ".")
    defer: ILFree(item)
    if SHOpenFolderAndSelectItems(item, 0, nil, 0) < 0:
      return fail("Explorer couldn't open " & path & ".")
  else:
    # These would run as root too, found through PATH.
    if geteuid() == 0:
      return fail("Not available while Loadline runs as administrator. Its program file is " & path & ".")
    # The freedesktop file-manager interface selects the file (Nautilus,
    # Dolphin, Nemo, Thunar...); without it, open the folder instead.
    let uri = "file://" & path.multiReplace(("%", "%25"), (" ", "%20"), ("#", "%23"), ("'", "%27"))
    var shown = false
    if findExe("gdbus").len > 0:
      try:
        let p = startProcess("gdbus", args = ["call", "--session",
          "--dest", "org.freedesktop.FileManager1", "--object-path", "/org/freedesktop/FileManager1",
          "--method", "org.freedesktop.FileManager1.ShowItems", "['" & uri & "']", ""],
          options = {poUsePath, poStdErrToStdOut})
        shown = p.waitForExit(3000) == 0
        p.close()
      except OSError: discard
    if not shown:
      try:
        let p = startProcess("xdg-open", args = [path.parentDir], options = {poUsePath})
        p.close()
      except OSError:
        return fail("No file manager found to show " & path & ".")
  success()
