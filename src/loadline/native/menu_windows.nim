## Windows menu bar: File / View / Help on the webview's top-level window.
##
## Menu clicks arrive as WM_COMMAND on that window, so its window procedure
## is wrapped: menu commands are handled here, everything else goes on to
## webview's own procedure.
## Shortcut text after \t is a hint only: the keys are handled by the page,
## which has keyboard focus.

import std/widestrs
import commands, win32

var
  handler: CommandHandler
  aboutInfo: AboutInfo
  mainWindow, viewMenu, themeMenu, intervalMenu: Handle
  previousProc: WndProc

proc showAbout() =
  let a = aboutInfo
  MessageBoxW(mainWindow, newWideCString(a.name & " " & a.version & "\n\n" & a.comments & "\n\n" &
                                         a.copyright & "\nLicense: " & a.license),
              newWideCString("About " & a.name), MB_ICONINFORMATION)

proc windowProc(window: Handle; message: uint32; wParam: uint; lParam: int): int {.stdcall.} =
  if message == WM_COMMAND and wParam <= 0xFFFF and lParam == 0:   # from a menu
    case (let c = toCommand(wParam.int); c)
    of mcNone: discard
    of mcAbout:
      showAbout()
      return 0
    else:
      handler(c)
      return 0
  CallWindowProcW(previousProc, window, message, wParam, lParam)

proc add(menu: Handle; text: string; command: MenuCommand) = menu.add(text, ord(command))

proc install*(window, widget: pointer; about: AboutInfo; onCommand: CommandHandler) =
  handler = onCommand
  aboutInfo = about
  mainWindow = window
  let bar = CreateMenu()

  let file = bar.addMenu("&File")
  file.add "&Settings…\tCtrl+,", mcSettings
  if about.offerAdmin: file.add "&Relaunch as administrator…", mcAdmin
  file.separator
  file.add "E&xit\tAlt+F4", mcQuit

  viewMenu = bar.addMenu("&View")
  viewMenu.add "&Pause updates\tSpace", mcPause
  viewMenu.separator
  themeMenu = viewMenu.addMenu("&Theme")
  themeMenu.add "&System", mcThemeSystem
  themeMenu.add "&Light", mcThemeLight
  themeMenu.add "&Dark", mcThemeDark
  intervalMenu = viewMenu.addMenu("&Refresh every")
  intervalMenu.add "0.5 seconds", mcInterval500
  intervalMenu.add "&1 second", mcInterval1000
  intervalMenu.add "&2 seconds", mcInterval2000
  intervalMenu.add "&5 seconds", mcInterval5000
  viewMenu.separator
  viewMenu.add "&Find process…\tCtrl+F", mcFind

  bar.addMenu("&Help").add "&About " & about.name, mcAbout

  SetMenu(mainWindow, bar)
  previousProc = replaceWndProc(mainWindow, windowProc)

proc checkOne(menu: Handle; commands: Slice[MenuCommand]; checked: MenuCommand) =
  CheckMenuRadioItem(menu, commands.a.uint32, commands.b.uint32, checked.uint32, 0)

proc update*(theme, interval: MenuCommand; paused: bool) =
  if viewMenu.isNil: return
  themeMenu.checkOne themeCommands, theme
  intervalMenu.checkOne intervalCommands, interval
  CheckMenuItem(viewMenu, mcPause.uint32, if paused: MF_CHECKED else: 0)
