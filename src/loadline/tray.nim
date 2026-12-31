## Menu bar extra (macOS), notification-area icon (Windows) or AppIndicator
## (Linux) with the chosen readings and a summary of the latest sample. While it is
## on, closing the window hides it and the app keeps running from the icon.

when defined(nimony):
  {.feature: "v2".}

import webview, traytext, panel, native/commands

when defined(macosx): import native/tray_macos as native
elif defined(windows): import native/tray_windows as native
elif not gtk4: import native/tray_gtk as native
# AppIndicator menus are GTK 3.

const supported = declared(native.install)

when defined(macosx):
  import std/options
  import native/panel_macos as native_panel

var enabled: bool

proc trayAvailable*(): bool =
  ## False on Linux without an AppIndicator library.
  when supported: native.available() else: false

proc installTray*(view: Webview; appName, iconPng: string; onCommand: proc (cmd: MenuCommand)) =
  ## Hooks up the window; the icon appears once `setTrayEnabled(true)`.
  ## `iconPng` is for Linux, which needs a picture file.
  when supported: native.install(view.nativeWindow, appName, iconPng, onCommand)

proc setTrayEnabled*(on: bool) =
  ## Turning it off while the window is hidden shows the window again, so the
  ## app can't end up with no way back.
  if on != enabled:
    enabled = on
    when supported: native.setEnabled(on)

proc trayEnabled*(): bool = enabled

proc updateTray*(title, tooltip: string; cells: openArray[TrayCell]; lines: openArray[string];
                 paused: bool) =
  ## `cells` are what macOS draws in the menu bar; `title` is the same as plain
  ## text, for Linux panels and VoiceOver. `tooltip` is one line, for Windows.
  ## `lines` are the read-only summary at the top of the tray menu.
  if not enabled: return
  when supported: native.update(title, tooltip, cells, lines, paused)

proc updatePanel*(kind: PanelKind; p: Panel) =
  ## What a click on a reading shows (macOS only).
  when defined(macosx):
    if enabled: native_panel.update(kind, p)

proc netPanelOpen*(): bool {.nimcall, gcsafe.} =
  ## Safe from any thread.
  when defined(macosx): openPanel() == some pkNet else: false

proc removeTray*() =
  ## Before exit: Windows otherwise leaves a dead icon behind until the mouse
  ## passes over it.
  when supported: native.remove()
