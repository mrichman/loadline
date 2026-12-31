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

when defined(nimony):
  {.feature: "v2".}

import webview, native/commands
export MenuCommand, AboutInfo

when defined(macosx): import native/menu_macos as native
elif defined(windows): import native/menu_windows as native
elif not gtk4: import native/menu_gtk as native
# GTK 4 has no menu bar widget.

proc installMenu*(view: Webview; about: AboutInfo; onCommand: proc (cmd: MenuCommand)) =
  when declared(native.install):
    native.install(view.nativeWindow, view.nativeWidget, about, onCommand)

proc updateMenu*(theme: string; intervalMs: int; paused: bool) =
  when declared(native.update):
    native.update(themeCommand(theme), intervalCommand(intervalMs), paused)
