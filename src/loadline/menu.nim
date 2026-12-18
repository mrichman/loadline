## Native menu bar.
##
## * macOS: app menu (About, Settings… ⌘,, Services, Hide, Quit ⌘Q), Edit
##   (which WKWebView needs for copy/paste), View, Window
## * Windows: File (Settings…, Exit), View, Help (About)
## * Linux (GTK 3): File (Preferences…, Quit), View, Help (About)
##
## About is shown with each platform's own about box. Every other command is
## passed to `onCommand`; the UI keeps the check marks (theme, refresh
## interval, paused) current through `updateMenu`.

import webview

type MenuCommand* = enum
  ## Values match the LL_CMD_* constants in native/menu.h.
  mcNone, mcSettings, mcQuit, mcPause, mcThemeSystem, mcThemeLight, mcThemeDark,
  mcInterval500, mcInterval1000, mcInterval2000, mcInterval5000, mcFind, mcAbout

type
  AboutInfo* = object
    name*, version*, comments*, copyright*, license*: string
    iconPng*: string   ## PNG bytes
  NmAbout = object   # same layout as ll_about_info in native/menu.h
    name, version, comments, copyright, license: cstring
    iconPng: ptr char
    iconLen: clong
  NmMenuCb = proc (cmd: cint) {.cdecl.}

when defined(macosx):
  {.compile: "native/menu_macos.m".}
elif defined(windows):
  {.compile: "native/menu_windows.c".}
else:
  {.compile: "native/menu_gtk.c".}

proc ll_menu_install(window, widget: pointer; about: ptr NmAbout; cb: NmMenuCb)
  {.importc, cdecl.}
proc ll_menu_update(theme, intervalMs, paused: cint) {.importc, cdecl.}

var
  handler: proc (cmd: MenuCommand)
  aboutStrings: AboutInfo   # keeps the strings alive; C copies only the pointers

proc onMenu(cmd: cint) {.cdecl.} =
  if handler != nil and cmd in ord(mcSettings) .. ord(mcFind):
    handler(MenuCommand(cmd))

proc installMenu*(view: Webview; about: AboutInfo; onCommand: proc (cmd: MenuCommand)) =
  handler = onCommand
  aboutStrings = about
  var a = NmAbout(name: aboutStrings.name.cstring, version: aboutStrings.version.cstring,
                  comments: aboutStrings.comments.cstring,
                  copyright: aboutStrings.copyright.cstring,
                  license: aboutStrings.license.cstring,
                  iconPng: (if aboutStrings.iconPng.len > 0: addr aboutStrings.iconPng[0] else: nil),
                  iconLen: aboutStrings.iconPng.len.clong)
  ll_menu_install(view.nativeWindow, view.nativeWidget, addr a, onMenu)

proc updateMenu*(theme: string; intervalMs: int; paused: bool) =
  let t = case theme
          of "light": 1
          of "dark": 2
          else: 0
  ll_menu_update(t.cint, intervalMs.cint, paused.cint)
