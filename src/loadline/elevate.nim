## Running Loadline with administrator rights, which lets it see and quit
## every user's processes.
##
## The OS asks for the password in its own dialog, so Loadline never sees it:
## `osascript` (Authorization Services) on macOS, UAC on Windows, polkit's
## `pkexec` on Linux. The new copy waits for this one to exit before it opens
## its window, as two copies can't share the web view's data.
##
## On macOS and Linux the new copy runs as root, but keeps using the settings
## file of the user who started it. It reads and writes that file with the
## user's own rights: a root process writing to a path that a user controls
## could be made to overwrite any file.

when defined(nimony):
  {.feature: "v2".}

import std/[os, strutils]

type Elevation* = enum
  elStarted      ## the new copy is starting: this one should exit
  elCancelled    ## the user closed the password dialog
  elFailed

when defined(windows):
  import std/widestrs
  proc ShellExecuteW(window: pointer; verb, file, params, folder: WideCString;
                     show: int32): int {.stdcall, dynlib: "shell32", importc.}
  proc CoInitializeEx(reserved: pointer; model: uint32): int32 {.stdcall, dynlib: "ole32", importc.}
  proc GetLastError(): uint32 {.stdcall, dynlib: "kernel32", importc.}
  proc OpenProcess(access: uint32; inherit: int32; pid: uint32): pointer {.
    stdcall, dynlib: "kernel32", importc.}
  proc WaitForSingleObject(h: pointer; ms: uint32): uint32 {.stdcall, dynlib: "kernel32", importc.}
  proc CloseHandle(h: pointer): int32 {.stdcall, dynlib: "kernel32", importc.}
else:
  import std/[osproc, streams]
  when defined(nimony):
    import std/syncio
    import platform/nimony_posix as posix
  else: import std/posix
  import compat

proc canElevate*(): bool =
  when defined(linux): not isAdmin() and fileExists("/usr/bin/pkexec")
  else: not isAdmin()

# ------------------------------------------------------------ the first copy

const appleScript* = """
on run argv
  set theCommand to ""
  repeat with anArgument in argv
    set theCommand to theCommand & quoted form of (anArgument as text) & " "
  end repeat
  do shell script theCommand & "> /dev/null 2>&1 &" with prompt "Loadline needs administrator rights to show and quit the processes of all users." with administrator privileges
end run
"""

proc relaunchArgs*(): seq[string] =
  ## For the new copy: which process to wait for, and whose settings to use.
  result = @["--after:" & $getCurrentProcessId()]
  when not defined(windows): result.add "--user:" & $getuid()

proc startAsAdmin*(window: pointer = nil): tuple[outcome: Elevation, message: string] {.gcsafe.} =
  ## Shows the OS's password dialog and waits for it. `window` is the one to
  ## show it over, on Windows.
  let exe = getAppFilename()
  when defined(windows):
    const cancelled = 1223'u32   # ERROR_CANCELLED
    discard CoInitializeEx(nil, 2)   # COINIT_APARTMENTTHREADED, for shell extensions
    if ShellExecuteW(window, newWideCString("runas"), newWideCString(exe),
                     newWideCString(relaunchArgs().join(" ")), nil, 1) > 32: return (elStarted, "")
    let error = GetLastError()
    if error == cancelled: (elCancelled, "")
    else: (elFailed, "Windows couldn't start it (error " & $error & ").")
  else:
    try:
      when defined(macosx):
        let p = startProcess("/usr/bin/osascript",
                             args = @["-e", appleScript, exe] & relaunchArgs(),
                             options = {poStdErrToStdOut})
      else:
        # pkexec clears the environment, and the window needs to find the
        # display. The user's runtime folder isn't passed on, so that root
        # leaves no files in it.
        var env: seq[string]
        for name in ["DISPLAY", "XAUTHORITY", "LANG", "GDK_BACKEND"]:
          if existsEnv(name): env.add name & "=" & getEnv(name)
        if existsEnv("DISPLAY") and not existsEnv("XAUTHORITY"):
          env.add "XAUTHORITY=" & getHomeDir() / ".Xauthority"
        let wayland = getEnv("WAYLAND_DISPLAY")
        if wayland.len > 0:
          env.add "WAYLAND_DISPLAY=" & (if wayland.isAbsolute: wayland
                                        else: getEnv("XDG_RUNTIME_DIR") / wayland)
        let p = startProcess("/usr/bin/pkexec",
          args = @["/usr/bin/env"] & env &
                 @["/bin/sh", "-c", "\"$0\" \"$@\" >/dev/null 2>&1 </dev/null &", exe] & relaunchArgs(),
          options = {poStdErrToStdOut})
      let output = p.outputStream.readAll.strip
      let code = p.waitForExit
      p.close()
      if code == 0: (elStarted, "")
      # osascript: "User canceled. (-128)"; pkexec: 126 is a closed dialog.
      elif "-128" in output or (defined(linux) and code == 126): (elCancelled, "")
      else: (elFailed, if output.len > 0: output.splitLines[^1] else: "The system refused.")
    except CatchableError as e:
      (elFailed, errorText(e))

# ----------------------------------------------------------- the second copy

proc waitForExit*(pid: int; ms = 10_000) =
  ## Until the copy that started this one is gone.
  when defined(windows):
    const synchronize = 0x0010_0000'u32
    let h = OpenProcess(synchronize, 0, pid.uint32)
    if h != nil:
      discard WaitForSingleObject(h, ms.uint32)
      discard CloseHandle(h)
  else:
    for _ in 0 ..< ms div 50:
      if kill(Pid(pid), 0) != 0 and errno == ESRCH: return
      sleep 50

when not defined(windows):
  type User* = object
    uid: Uid
    gid: Gid
    home*: string

  var settingsUser: User   # home "" unless running as root for someone else

  when defined(nimony):
    # Changing the environment can raise there. Going on as root with the
    # user's folders still in it would leave root's files in them.
    proc putEnv(name, value: string) =
      try: os.putEnv(name, value)
      except: quit "can't change the environment"
    proc delEnv(name: string) =
      try: os.delEnv(name)
      except: quit "can't change the environment"

  proc findUser*(uid: int): User =
    ## `home` is "" if there is no such user.
    let u = getpwuid(Uid(uid))
    result = User()
    if u != nil: result = User(uid: u.pw_uid, gid: u.pw_gid, home: textAt(u.pw_dir))

  proc useSettingsOf*(uid = -1) =
    ## When running as root: whose settings to use, by default whoever ran sudo.
    if not isAdmin(): return
    var id = uid
    if id < 0:
      id = try: parseInt(getEnv("SUDO_UID", "0")) except CatchableError: 0
    if id <= 0: return
    settingsUser = findUser(id)
    # What the web view caches belongs in root's own home folder: files of
    # root's in the user's would get in the way of a normal launch.
    let root = getpwuid(Uid(0))
    if root != nil: putEnv("HOME", textAt(root.pw_dir))
    let wayland = getEnv("WAYLAND_DISPLAY")
    if wayland.len > 0 and not wayland.isAbsolute:   # it's in the folder dropped below
      putEnv("WAYLAND_DISPLAY", getEnv("XDG_RUNTIME_DIR") / wayland)
    for name in ["XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME", "XDG_RUNTIME_DIR"]: delEnv(name)

  proc settingsHome*(): string =
    ## "" for the usual place.
    settingsUser.home

  when defined(nimony): {.pragma: mayRaise, raises.}
  else: {.pragma: mayRaise.}

  proc cannotSwitch*() {.mayRaise.} =
    ## For `withSettingsRights`.
    raiseError(IOError, "can't switch to the user's rights")

  template withSettingsRights*(body: untyped) =
    ## Runs `body` with the rights of the user whose settings are in use.
    if settingsUser.home.len == 0: body
    else:
      let group = getegid()
      if setegid(settingsUser.gid) != 0 or seteuid(settingsUser.uid) != 0:
        discard setegid(group)
        cannotSwitch()
      try: body
      finally:
        discard seteuid(Uid(0))
        discard setegid(group)
else:
  proc useSettingsOf*(uid = -1) = discard
  proc settingsHome*(): string = ""
  template withSettingsRights*(body: untyped) = body
