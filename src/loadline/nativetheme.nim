## Keeps the native window chrome (title bar) in step with the app's theme.
##
## * macOS   – sets NSWindow.appearance (nil follows the system setting)
## * Windows – DWMWA_USE_IMMERSIVE_DARK_MODE on the HWND
## * Linux   – GtkSettings "gtk-application-prefer-dark-theme"

type ThemeMode* = enum
  tmSystem = "system", tmLight = "light", tmDark = "dark"

when defined(macosx):
  {.passL: "-framework AppKit".}
  proc objc_getClass(name: cstring): pointer {.importc, header: "<objc/runtime.h>".}
  proc sel_registerName(name: cstring): pointer {.importc, header: "<objc/runtime.h>".}
  proc objc_msgSend() {.importc, header: "<objc/message.h>".}

  type MsgSend1 = proc (self, sel, arg: pointer): pointer {.cdecl.}
  let send1 = cast[MsgSend1](objc_msgSend)

  proc nsString(s: string): pointer =
    send1(objc_getClass("NSString"), sel_registerName("stringWithUTF8String:"),
          cast[pointer](s.cstring))

  proc applyNativeTheme*(window: pointer; mode: ThemeMode; effectiveDark: bool) =
    if window.isNil: return
    var appearance: pointer = nil
    if mode != tmSystem:
      let name = if mode == tmDark: "NSAppearanceNameDarkAqua" else: "NSAppearanceNameAqua"
      appearance = send1(objc_getClass("NSAppearance"),
                         sel_registerName("appearanceNamed:"), nsString(name))
    discard send1(window, sel_registerName("setAppearance:"), appearance)

elif defined(windows):
  {.passL: "-ldwmapi".}
  proc DwmSetWindowAttribute(hwnd: pointer; attr: uint32; value: pointer;
                             size: uint32): int32 {.stdcall, importc, header: "<dwmapi.h>".}
  proc SetWindowPos(hwnd, after: pointer; x, y, cx, cy: cint; flags: cuint): int32 {.
    stdcall, importc, header: "<windows.h>".}
  const
    DWMWA_USE_IMMERSIVE_DARK_MODE = 20'u32
    SWP_REDRAW_FRAME = 0x0001'u32 or 0x0002 or 0x0004 or 0x0010 or 0x0020  # NOSIZE|NOMOVE|NOZORDER|NOACTIVATE|FRAMECHANGED

  proc applyNativeTheme*(window: pointer; mode: ThemeMode; effectiveDark: bool) =
    if window.isNil: return
    var dark: int32 = if effectiveDark: 1 else: 0
    discard DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE, addr dark, 4)
    discard SetWindowPos(window, nil, 0, 0, 0, 0, SWP_REDRAW_FRAME.cuint)

elif defined(linux) or defined(bsd):
  proc gtk_settings_get_default(): pointer {.importc, header: "<gtk/gtk.h>".}
  proc g_object_set(obj: pointer; name: cstring) {.importc, varargs, header: "<gtk/gtk.h>".}

  proc applyNativeTheme*(window: pointer; mode: ThemeMode; effectiveDark: bool) =
    # In "system" mode leave GTK alone so it keeps following the desktop.
    if mode == tmSystem: return
    let settings = gtk_settings_get_default()
    if settings.isNil: return
    g_object_set(settings, "gtk-application-prefer-dark-theme",
                 cint(mode == tmDark), nil)

else:
  proc applyNativeTheme*(window: pointer; mode: ThemeMode; effectiveDark: bool) = discard
