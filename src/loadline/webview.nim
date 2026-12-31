## Thin Nim binding for the vendored webview/webview C library (v0.12.0).
##
## The library is compiled straight into the executable from
## `vendor/webview/webview.cc`, so no shared library has to ship with the app.
## The native backend is picked per OS:
##
## * macOS   – Cocoa + WKWebView
## * Linux   – GTK + WebKitGTK (found with pkg-config)
## * Windows – Win32 + Microsoft Edge WebView2 (needs `WebView2.h` at build time)

when defined(nimony):
  {.feature: "v2".}

import std/strutils

# Compile-time paths are joined with "/" rather than std/os's `/`: when
# cross-compiling, `/` uses the *target's* separator ("\\" for Windows), which
# breaks paths on a Linux/macOS build host. Every OS accepts "/".
when not defined(nimony):
  const
    srcDir = currentSourcePath().replace('\\', '/').rsplit('/', 1)[0]   # src/loadline
    vendorRoot = srcDir & "/../../vendor"
    vendorDir = vendorRoot & "/webview"
    cxxFlags = "-std=c++14 -DWEBVIEW_STATIC -I\"" & vendorDir & "\""

when defined(nimony):   # macOS only, see platform/nimony_posix.nim
  import std/syncio
  import compat
  {.passL: "-framework WebKit -framework Cocoa -lc++".}
  {.compile("${path}/../../vendor/webview/webview.cc",
            "-std=c++14 -DWEBVIEW_STATIC -I${path}/../../vendor/webview").}

elif defined(macosx):
  {.passL: "-framework WebKit -framework Cocoa".}
  {.compile(vendorDir & "/webview.cc", cxxFlags).}

elif defined(linux) or defined(bsd):
  ## Prefer GTK 3 + WebKitGTK 4.1, then fall back to the older 4.0 ABI and
  ## finally to GTK 4 + WebKitGTK 6.0.
  const pkgCandidates = ["gtk+-3.0 webkit2gtk-4.1", "gtk+-3.0 webkit2gtk-4.0",
                         "gtk4 webkitgtk-6.0"]
  proc findPkg(): string {.compileTime.} =
    for pkgs in pkgCandidates:
      if gorgeEx("pkg-config --exists " & pkgs).exitCode == 0:
        return pkgs
    raise newException(ValueError,
      "WebKitGTK development files not found. Install e.g. " &
      "libgtk-3-dev and libwebkit2gtk-4.1-dev (Debian/Ubuntu).")
  const
    gtkPkgs = findPkg()
    gtkCflags = staticExec("pkg-config --cflags " & gtkPkgs).strip
    gtkLibs = staticExec("pkg-config --libs " & gtkPkgs).strip
    gtk4* = gtkPkgs.startsWith("gtk4")
  {.passC: gtkCflags.}
  {.passL: gtkLibs & " -lstdc++ -ldl".}
  {.compile(vendorDir & "/webview.cc", cxxFlags & " " & gtkCflags).}

elif defined(windows):
  ## `WebView2.h` comes from Microsoft's WebView2 SDK NuGet package. The
  ## `nimble webview2` task downloads it into `vendor/webview2/`.
  import std/staticos
  const webview2Inc = vendorRoot & "/webview2"
  when not staticFileExists(webview2Inc & "/WebView2.h"):
    {.error: "vendor/webview2/WebView2.h is missing: run `nimble webview2` first.".}
  {.passC: "-DWIN32_LEAN_AND_MEAN".}
  {.passL: "-static -lstdc++ -ladvapi32 -lole32 -lshell32 -lshlwapi " &
           "-luser32 -lversion -luuid".}
  {.compile(vendorDir & "/webview.cc",
            cxxFlags & " -I\"" & webview2Inc & "\"").}

else:
  {.error: "Unsupported platform for webview".}

when not defined(nimony): import compat

type
  Webview* = distinct pointer
  WebviewError* = enum
    weMissingDependency = -5, weCanceled = -4, weInvalidState = -3,
    weInvalidArgument = -2, weUnspecified = -1, weOk = 0, weDuplicate = 1,
    weNotFound = 2
  SizeHint* = enum
    shNone = 0, shMin = 1, shMax = 2, shFixed = 3
  BindCallback* = proc (id, req: cstring; arg: pointer) {.cdecl.}
  DispatchCallback* = proc (w: Webview; arg: pointer) {.cdecl.}

{.push cdecl, importc.}
proc webview_create(debug: cint; window: pointer): Webview
proc webview_destroy(w: Webview): WebviewError
proc webview_run(w: Webview): WebviewError
proc webview_terminate(w: Webview): WebviewError
proc webview_dispatch(w: Webview; fn: DispatchCallback; arg: pointer): WebviewError
proc webview_get_window(w: Webview): pointer
proc webview_get_native_handle(w: Webview; kind: cint): pointer
proc webview_set_title(w: Webview; title: cstring): WebviewError
proc webview_set_size(w: Webview; width, height: cint; hints: SizeHint): WebviewError
proc webview_navigate(w: Webview; url: cstring): WebviewError
proc webview_set_html(w: Webview; html: cstring): WebviewError
proc webview_init(w: Webview; js: cstring): WebviewError
proc webview_eval(w: Webview; js: cstring): WebviewError
proc webview_bind(w: Webview; name: cstring; fn: BindCallback; arg: pointer): WebviewError
proc webview_return(w: Webview; id: cstring; status: cint; result: cstring): WebviewError
{.pop.}

proc fail(message: string) =
  when defined(nimony): quit "webview: " & message   # nothing could handle it
  else: raise newException(OSError, "webview: " & message)

proc check(err: WebviewError; what: string) =
  if err != weOk: fail what & " failed (" & $err & ")"

proc isNil*(w: Webview): bool = pointer(w) == nil

proc newWebview*(debug = false): Webview =
  ## Creates a top-level window with an embedded browser view.
  result = webview_create(debug.cint, nil)
  if result.isNil:
    fail "could not create a window (is a display/WebView runtime available?)"

proc destroy*(w: Webview) = check webview_destroy(w), "destroy"
proc run*(w: Webview) = check webview_run(w), "run"
proc terminate*(w: Webview) = check webview_terminate(w), "terminate"
proc nativeWindow*(w: Webview): pointer =
  ## NSWindow* on macOS, GtkWindow* on Linux, HWND on Windows.
  webview_get_window(w)
proc nativeWidget*(w: Webview): pointer =
  ## The browser widget itself (WKWebView*, WebKitWebView*, or the WebView2
  ## host window), as opposed to the top-level window.
  webview_get_native_handle(w, 1)   # WEBVIEW_NATIVE_HANDLE_KIND_UI_WIDGET
proc `title=`*(w: Webview; title: string) =
  var title = title
  check webview_set_title(w, title.toCString), "set_title"
proc setSize*(w: Webview; width, height: int; hint = shNone) =
  check webview_set_size(w, width.cint, height.cint, hint), "set_size"
proc navigate*(w: Webview; url: string) =
  var url = url
  check webview_navigate(w, url.toCString), "navigate"
proc `html=`*(w: Webview; html: string) =
  var html = html
  check webview_set_html(w, html.toCString), "set_html"
proc addInitScript*(w: Webview; js: string) =
  var js = js
  check webview_init(w, js.toCString), "init"
proc eval*(w: Webview; js: string) =
  var js = js
  check webview_eval(w, js.toCString), "eval"
proc dispatch*(w: Webview; fn: DispatchCallback; arg: pointer = nil) =
  check webview_dispatch(w, fn, arg), "dispatch"
proc bindRaw*(w: Webview; name: string; fn: BindCallback; arg: pointer) =
  var cname = name
  check webview_bind(w, cname.toCString, fn, arg), "bind " & name
proc respond*(w: Webview; id: cstring; status: int; json: string) =
  ## Resolves (status 0) or rejects (non-zero) the JS promise for call `id`.
  var json = json
  check webview_return(w, id, status.cint, json.toCString), "return"
