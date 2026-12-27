## Linux tray icon through AppIndicator (StatusNotifierItem), which KDE,
## Cinnamon, XFCE, MATE, Budgie and GNOME with the AppIndicator extension
## show in their panels.
##
## The library is loaded at run time, so Loadline neither links against it
## nor needs it installed: without libayatana-appindicator3 (or the older
## libappindicator3) `available` is false and the UI hides the setting.
## AppIndicator has no click callback, only a menu, so "Show Loadline" lives
## in the menu.

import std/[dynlib, os]
import commands, gtk, ../traytext

type
  Indicator = pointer
  Api = object
    ## The few AppIndicator entry points used.
    newWithPath: proc (id, icon: cstring; category: cint; path: cstring): Indicator {.cdecl.}
    setStatus: proc (i: Indicator; status: cint) {.cdecl.}
    setMenu: proc (i: Indicator; menu: Widget) {.cdecl.}
    setLabel: proc (i: Indicator; label, widthGuide: cstring) {.cdecl.}
    setTitle: proc (i: Indicator; title: cstring) {.cdecl.}   # nil in old versions

const
  applicationStatus = 0.cint
  passive = 0.cint
  active = 1.cint

var
  api: Api
  tried, loaded: bool
  handler: CommandHandler
  mainWindow, menu, pauseItem, summaryEnd: Widget
  indicator: Indicator
  lineItems: seq[Widget]
  enabled, paused: bool

proc available*(): bool =
  if not tried:
    tried = true
    for name in ["libayatana-appindicator3.so.1", "libappindicator3.so.1"]:
      let lib = loadLib(name)
      if lib.isNil: continue
      template load(entry: untyped; symbol: string) =
        api.entry = cast[typeof(api.entry)](lib.symAddr(symbol))
      load newWithPath, "app_indicator_new_with_path"
      load setStatus, "app_indicator_set_status"
      load setMenu, "app_indicator_set_menu"
      load setLabel, "app_indicator_set_label"
      load setTitle, "app_indicator_set_title"
      loaded = api.newWithPath != nil and api.setStatus != nil and api.setMenu != nil and
               api.setLabel != nil
      break
  loaded

proc showWindow() =
  gtk_widget_show(mainWindow)
  gtk_window_present(mainWindow)

proc activated(item: Widget; data: pointer) {.cdecl.} =
  case (let c = toCommand(cast[int](data)); c)
  of mcNone: discard
  of mcShow: showWindow()
  else: handler(c)

proc closing(window: Widget; event, data: pointer): cint {.cdecl.} =
  ## With the tray on, closing the window hides it; returning 1 stops GTK
  ## from destroying it (which would end webview's main loop).
  if enabled:
    gtk_widget_hide(window)
    result = 1

proc add(menu: Widget; label: string; command: MenuCommand): Widget {.discardable.} =
  result = gtk_menu_item_new_with_label(label.cstring)
  result.onActivate(activated, ord(command))
  gtk_menu_shell_append(menu, result)

proc writeIcon(png: string): string =
  ## AppIndicator takes an icon name plus a folder to look in, not pixels, so
  ## the app icon goes into a per-user cache folder. "" if that fails.
  if png.len == 0: return
  let dir = getCacheDir("loadline")
  try:
    if not dirExists(dir):
      createDir(dir)
      setFilePermissions(dir, {fpUserRead, fpUserWrite, fpUserExec})
    writeFile(dir / "loadline-tray.png", png)
    result = dir
  except OSError, IOError: discard

proc install*(window: pointer; appName, iconPng: string; onCommand: CommandHandler) =
  mainWindow = window
  handler = onCommand
  mainWindow.connect("delete-event", cast[pointer](closing))
  if not available(): return

  let iconDir = writeIcon(iconPng)
  let icon = if iconDir.len > 0: "loadline-tray" else: "utilities-system-monitor"
  indicator = api.newWithPath("loadline", icon.cstring, applicationStatus, iconDir.cstring)
  if api.setTitle != nil: api.setTitle(indicator, appName.cstring)

  menu = gtk_menu_new()
  summaryEnd = menu.separator   # the summary goes above this
  menu.add "Show " & appName, mcShow
  pauseItem = menu.add("Pause Updates", mcPause)
  menu.separator
  menu.add "Quit " & appName, mcQuit
  gtk_widget_show_all(menu)
  api.setMenu(indicator, menu)

proc remove*() =
  if not indicator.isNil: api.setStatus(indicator, passive)

proc setEnabled*(on: bool) =
  enabled = on and not indicator.isNil
  if not indicator.isNil: api.setStatus(indicator, if on: active else: passive)
  if not enabled and not mainWindow.isNil and gtk_widget_get_visible(mainWindow) == 0:
    showWindow()

proc update*(title, tooltip: string; cells: openArray[TrayCell]; lines: openArray[string];
             isPaused: bool) =
  if indicator.isNil: return
  # The second string is a width guide; the title is already padded.
  api.setLabel(indicator, title.cstring, title.cstring)
  if isPaused != paused:
    gtk_menu_item_set_label(pauseItem, if isPaused: cstring"Resume Updates" else: cstring"Pause Updates")
  paused = isPaused
  while lineItems.len < lines.len:
    let item = gtk_menu_item_new_with_label("")
    gtk_widget_set_sensitive(item, 0)
    gtk_menu_shell_insert(menu, item, lineItems.len.cint)
    gtk_widget_show(item)
    lineItems.add item
  while lineItems.len > lines.len:
    gtk_widget_destroy(lineItems.pop)
  for i, line in lines:
    gtk_menu_item_set_label(lineItems[i], line.cstring)
  gtk_widget_set_visible(summaryEnd, cint(lines.len > 0))
