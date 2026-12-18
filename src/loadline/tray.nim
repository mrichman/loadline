## Menu bar extra (macOS), notification-area icon (Windows) or AppIndicator
## (Linux) with the CPU load and a summary of the latest sample. While it is
## on, closing the window hides it and the app keeps running from the icon.
## See native/tray.h.

import webview, menu

when defined(macosx):
  {.compile: "native/tray_macos.m".}
elif defined(windows):
  {.compile: "native/tray_windows.c".}
  {.passL: "-lshell32".}
else:
  {.compile: "native/tray_gtk.c".}
  {.passL: "-ldl".}   # dlopen, for glibc before 2.34

type NmTrayCb = proc (cmd: cint) {.cdecl.}

proc ll_tray_available(): cint {.importc, cdecl.}
proc ll_tray_install(window: pointer; appName: cstring; iconPng: ptr char; iconLen: clong;
                     cb: NmTrayCb) {.importc, cdecl.}
proc ll_tray_set_enabled(on: cint) {.importc, cdecl.}
proc ll_tray_update(title, tooltip: cstring; lines: cstringArray; nlines, paused: cint)
  {.importc, cdecl.}
proc ll_tray_remove() {.importc, cdecl.}

var
  handler: proc (cmd: MenuCommand)
  enabled: bool

proc onTray(cmd: cint) {.cdecl.} =
  if handler != nil and cmd in ord(mcSettings) .. ord(mcFind):
    handler(MenuCommand(cmd))

proc trayAvailable*(): bool =
  ## False on Linux without an AppIndicator library.
  ll_tray_available() != 0

proc installTray*(view: Webview; appName, iconPng: string; onCommand: proc (cmd: MenuCommand)) =
  ## Hooks up the window; the icon appears once `setTrayEnabled(true)`.
  handler = onCommand
  ll_tray_install(view.nativeWindow, appName.cstring,
                  (if iconPng.len > 0: unsafeAddr iconPng[0] else: nil), iconPng.len.clong, onTray)

proc setTrayEnabled*(on: bool) =
  if on != enabled:
    enabled = on
    ll_tray_set_enabled(on.cint)

proc trayEnabled*(): bool = enabled

proc updateTray*(title, tooltip: string; lines: openArray[string]; paused: bool) =
  if not enabled: return
  let arr = allocCStringArray(lines)
  defer: deallocCStringArray(arr)
  ll_tray_update(title.cstring, tooltip.cstring, arr, lines.len.cint, paused.cint)

proc removeTray*() = ll_tray_remove()
