## Windows notification-area ("system tray") icon.
##
## The icon is the exe's own (resource 32512, see winres.nim); the tooltip
## carries the CPU and memory load. Left click shows the window, right click
## opens a menu with the latest sample, Show, Pause and Exit. The icon's
## messages arrive at the main window, whose procedure is wrapped once more
## (on top of menu_windows.nim's wrapper); with the tray on, WM_CLOSE hides the
## window instead of destroying it.

import std/widestrs
import commands, win32, ../traytext

const
  trayMessage = WM_APP + 0x4C
  appIcon = cast[Handle](32512)   # also IDI_APPLICATION, Windows' own stand-in

var
  handler: CommandHandler
  mainWindow: Handle
  previousProc: WndProc
  data: NotifyIconData
  taskbarCreated: uint32
  enabled, added, paused: bool
  name: string
  summary: seq[string]

proc showWindow() =
  ShowWindow(mainWindow, if IsIconic(mainWindow) != 0: SW_RESTORE else: SW_SHOW)
  SetForegroundWindow(mainWindow)

proc addIcon() = added = Shell_NotifyIconW(NIM_ADD, data) != 0

proc remove*() =
  if added: discard Shell_NotifyIconW(NIM_DELETE, data)
  added = false

proc showMenu() =
  let menu = CreatePopupMenu()
  for line in summary: menu.add line, 0, MF_GRAYED
  if summary.len > 0: menu.separator
  menu.add "&Show " & name, ord(mcShow)
  SetMenuDefaultItem(menu, mcShow.uint32, 0)
  menu.add (if paused: "&Resume updates" else: "&Pause updates"), ord(mcPause)
  menu.separator
  menu.add "E&xit", ord(mcQuit)

  var pointer: Point
  GetCursorPos(pointer)
  SetForegroundWindow(mainWindow)   # otherwise the menu won't close on an outside click
  let picked = TrackPopupMenu(menu, TPM_RETURNCMD or TPM_RIGHTBUTTON or TPM_NONOTIFY,
                              pointer.x, pointer.y, 0, mainWindow, nil)
  PostMessageW(mainWindow, WM_NULL, 0, 0)
  DestroyMenu(menu)
  case (let c = toCommand(picked); c)
  of mcNone: discard
  of mcShow: showWindow()
  else: handler(c)

proc windowProc(window: Handle; message: uint32; wParam: uint; lParam: int): int {.stdcall.} =
  if message == trayMessage:
    case uint32(lParam and 0xFFFF)
    of WM_LBUTTONUP, WM_LBUTTONDBLCLK: showWindow()
    of WM_RBUTTONUP, WM_CONTEXTMENU: showMenu()
    else: discard
    return 0
  if message == WM_CLOSE and enabled:
    ShowWindow(window, SW_HIDE)
    return 0
  if message == WM_DESTROY: remove()
  if message == taskbarCreated and taskbarCreated != 0 and enabled:
    addIcon()   # Explorer restarted
  CallWindowProcW(previousProc, window, message, wParam, lParam)

proc available*(): bool = true

proc install*(window: pointer; appName, iconPng: string; onCommand: CommandHandler) =
  mainWindow = window
  name = appName
  handler = onCommand
  taskbarCreated = RegisterWindowMessageW(newWideCString("TaskbarCreated"))
  data = NotifyIconData(size: sizeof(NotifyIconData).uint32, window: window, id: 1,
                        flags: NIF_ICON or NIF_MESSAGE or NIF_TIP, callbackMessage: trayMessage)
  data.icon = LoadImageW(GetModuleHandleW(nil), appIcon, IMAGE_ICON,
                         GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), 0)
  if data.icon.isNil: data.icon = LoadIconW(nil, appIcon)
  data.tip.store appName
  previousProc = replaceWndProc(window, windowProc)

proc setEnabled*(on: bool) =
  enabled = on
  if not on:
    remove()
    if IsWindowVisible(mainWindow) == 0: showWindow()
  elif not added: addIcon()

proc update*(title, tooltip: string; cells: openArray[TrayCell]; lines: openArray[string];
             isPaused: bool) =
  paused = isPaused
  summary = @lines
  data.tip.store tooltip
  if added: discard Shell_NotifyIconW(NIM_MODIFY, data)
