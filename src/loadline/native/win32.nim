## The parts of the Windows API that the menu and the tray icon use.

import std/widestrs

type
  Handle* = pointer
  WndProc* = proc (window: Handle; message: uint32; wParam: uint; lParam: int): int {.stdcall.}
  Point* = object
    x*, y*: int32
  NotifyIconData* = object
    ## NOTIFYICONDATAW
    size*: uint32
    window*: Handle
    id*, flags*, callbackMessage*: uint32
    icon*: Handle
    tip*: array[128, Utf16Char]
    state, stateMask: uint32
    info: array[256, Utf16Char]
    version: uint32
    infoTitle: array[64, Utf16Char]
    infoFlags: uint32
    guid: array[4, uint32]
    balloonIcon: Handle

when sizeof(pointer) == 8:
  static: doAssert sizeof(NotifyIconData) == 976   # what Windows checks `size` against

const
  WM_NULL* = 0x0000'u32
  WM_DESTROY* = 0x0002'u32
  WM_CLOSE* = 0x0010'u32
  WM_CONTEXTMENU* = 0x007B'u32
  WM_COMMAND* = 0x0111'u32
  WM_LBUTTONUP* = 0x0202'u32
  WM_LBUTTONDBLCLK* = 0x0203'u32
  WM_RBUTTONUP* = 0x0205'u32
  WM_APP* = 0x8000'u32

  MF_STRING* = 0x0000'u32
  MF_GRAYED* = 0x0001'u32
  MF_CHECKED* = 0x0008'u32
  MF_POPUP* = 0x0010'u32
  MF_SEPARATOR* = 0x0800'u32

  NIM_ADD* = 0'u32
  NIM_MODIFY* = 1'u32
  NIM_DELETE* = 2'u32
  NIF_MESSAGE* = 1'u32
  NIF_ICON* = 2'u32
  NIF_TIP* = 4'u32

  SW_HIDE* = 0'i32
  SW_SHOW* = 5'i32
  SW_RESTORE* = 9'i32
  TPM_RIGHTBUTTON* = 0x0002'u32
  TPM_NONOTIFY* = 0x0080'u32
  TPM_RETURNCMD* = 0x0100'u32
  MB_ICONINFORMATION* = 0x40'u32
  IMAGE_ICON* = 1'u32
  SM_CXSMICON* = 49'i32
  SM_CYSMICON* = 50'i32
  GWLP_WNDPROC = -4'i32

{.push stdcall, importc, dynlib: "user32.dll".}
proc CreateMenu*(): Handle
proc CreatePopupMenu*(): Handle
proc DestroyMenu*(menu: Handle): int32 {.discardable.}
proc AppendMenuW*(menu: Handle; flags: uint32; id: uint; text: WideCString): int32 {.discardable.}
proc SetMenu*(window, menu: Handle): int32 {.discardable.}
proc SetMenuDefaultItem*(menu: Handle; item, byPosition: uint32): int32 {.discardable.}
proc CheckMenuItem*(menu: Handle; id, flags: uint32): uint32 {.discardable.}
proc CheckMenuRadioItem*(menu: Handle; first, last, checked, flags: uint32): int32 {.discardable.}
proc TrackPopupMenu*(menu: Handle; flags: uint32; x, y, reserved: int32; window: Handle;
                     rect: pointer): int32
proc CallWindowProcW*(previous: WndProc; window: Handle; message: uint32; wParam: uint;
                      lParam: int): int
proc PostMessageW*(window: Handle; message: uint32; wParam: uint; lParam: int): int32 {.discardable.}
proc RegisterWindowMessageW*(name: WideCString): uint32
proc MessageBoxW*(window: Handle; text, title: WideCString; flags: uint32): int32 {.discardable.}
proc ShowWindow*(window: Handle; command: int32): int32 {.discardable.}
proc SetForegroundWindow*(window: Handle): int32 {.discardable.}
proc IsIconic*(window: Handle): int32
proc IsWindowVisible*(window: Handle): int32
proc GetCursorPos*(point: var Point): int32 {.discardable.}
proc GetSystemMetrics*(index: int32): int32
proc LoadImageW*(module, name: Handle; kind: uint32; width, height: int32; flags: uint32): Handle
proc LoadIconW*(module, name: Handle): Handle
{.pop.}
proc GetModuleHandleW*(name: WideCString): Handle {.stdcall, importc, dynlib: "kernel32.dll".}
proc Shell_NotifyIconW*(message: uint32; data: var NotifyIconData): int32 {.
  stdcall, importc, dynlib: "shell32.dll".}

when sizeof(pointer) == 8:
  proc setWindowLong(window: Handle; index: int32; value: WndProc): WndProc {.
    stdcall, importc: "SetWindowLongPtrW", dynlib: "user32.dll".}
else:   # 32-bit Windows only has the older name
  proc setWindowLong(window: Handle; index: int32; value: WndProc): WndProc {.
    stdcall, importc: "SetWindowLongW", dynlib: "user32.dll".}

proc replaceWndProc*(window: Handle; handler: WndProc): WndProc =
  ## Puts `handler` in front of the window's procedure, which is returned: pass
  ## it whatever `handler` doesn't deal with, using CallWindowProcW.
  setWindowLong(window, GWLP_WNDPROC, handler)

proc add*(menu: Handle; text: string; id: int; flags = MF_STRING) =
  AppendMenuW(menu, flags, id.uint, newWideCString(text))

proc addMenu*(menu: Handle; text: string): Handle =
  result = CreatePopupMenu()
  AppendMenuW(menu, MF_POPUP, cast[uint](result), newWideCString(text))

proc separator*(menu: Handle) = AppendMenuW(menu, MF_SEPARATOR, 0, nil)

proc store*(buffer: var openArray[Utf16Char]; text: string) =
  ## Copies as much of `text` as fits, with the terminating zero.
  let wide = newWideCString(text)
  let n = min(wide.len, buffer.len - 1)
  for i in 0 ..< n: buffer[i] = wide[i]
  buffer[n] = Utf16Char(0)
