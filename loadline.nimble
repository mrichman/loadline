# Package

version       = "1.0.0"
author        = "Mark Richman"
description   = "Cross-platform system monitor: Nim + native web view"
license       = "MIT"
srcDir        = "src"
bin           = @["loadline"]
binDir        = "build"

# Dependencies

requires "nim >= 2.2.0"

# Tasks

import std/[os, strutils]

const
  appName = "Loadline"
  bundleId = "com.markrichman.loadline"
  # Apple's linker ignores -s, so macOS binaries are stripped with `strip -x`.
  releaseFlags = "-d:release --opt:speed" & (when defined(macosx): "" else: " -d:strip")

proc nimc(flags, output: string) =
  exec "nim c " & flags & " --out:" & output.quoteShell & " src/loadline.nim"

task dev, "Build a debug binary with the web inspector enabled and run it":
  nimc("", "build/loadline_debug")
  exec "build" / "loadline_debug".toExe & " --debug"

task release, "Build an optimized binary into build/":
  when defined(windows):
    # -mwindows: GUI subsystem, so no console window opens next to the app.
    nimc(releaseFlags & " --app:gui", "build/loadline.exe")
  else:
    nimc(releaseFlags, "build/loadline")
    when defined(macosx): exec "strip -x build/loadline"

task dump, "Print one JSON snapshot of the system stats (no window)":
  nimc("", "build/loadline_debug")
  exec "build" / "loadline_debug".toExe & " --dump"

task test, "Run the unit tests":
  for t in ["tsysinfo", "ttraytext"]:
    exec "nim c -r --hints:off tests" / t & ".nim"

task webview2, "Windows: download WebView2.h into vendor/webview2/":
  # The header ships in Microsoft's WebView2 SDK NuGet package (a zip file).
  const ver = "1.0.2903.40"
  mkDir "vendor/webview2"
  when defined(windows):
    exec "powershell -NoProfile -Command \"" &
      "Invoke-WebRequest https://www.nuget.org/api/v2/package/Microsoft.Web.WebView2/" & ver &
      " -OutFile vendor/webview2/webview2.zip; " &
      "Expand-Archive -Force vendor/webview2/webview2.zip vendor/webview2/pkg; " &
      "Copy-Item vendor/webview2/pkg/build/native/include/*.h vendor/webview2/\""
  else:
    exec "curl -sSL -o vendor/webview2/webview2.zip https://www.nuget.org/api/v2/package/Microsoft.Web.WebView2/" & ver
    exec "unzip -oq vendor/webview2/webview2.zip 'build/native/include/*' -d vendor/webview2/pkg"
    exec "cp vendor/webview2/pkg/build/native/include/*.h vendor/webview2/"
    # For cross-compiling with MinGW on a case-sensitive file system:
    # WebView2.h includes "EventToken.h", MinGW ships <eventtoken.h>.
    writeFile "vendor/webview2/EventToken.h", "#include <eventtoken.h>\n"
  rmDir "vendor/webview2/pkg"
  rmFile "vendor/webview2/webview2.zip"

task bundle, "macOS: build a universal (arm64 + x86_64) Loadline.app into dist/":
  when not defined(macosx):
    quit "The bundle task only runs on macOS"
  let app = "dist" / appName & ".app"
  let contents = app / "Contents"
  for arch in ["arm64", "x86_64"]:
    let cpu = if arch == "arm64": "arm64" else: "amd64"
    nimc(releaseFlags & " --cpu:" & cpu & " --nimcache:build/nimcache_" & arch &
         " --passC:'-arch " & arch & " -mmacosx-version-min=11.0'" &
         " --passL:'-arch " & arch & " -mmacosx-version-min=11.0'",
         "build/loadline_" & arch)
    exec "strip -x build/loadline_" & arch
  rmDir app
  mkDir contents / "MacOS"
  mkDir contents / "Resources"
  exec "lipo -create -output " & quoteShell(contents / "MacOS" / "Loadline") &
       " build/loadline_arm64 build/loadline_x86_64"
  cpFile "assets/AppIcon.icns", contents / "Resources" / "AppIcon.icns"
  writeFile contents / "Info.plist", readFile("assets/Info.plist.in")
    .replace("@NAME@", appName).replace("@ID@", bundleId).replace("@VERSION@", version)
  # Ad-hoc signature: required to launch on Apple Silicon. Not notarized.
  exec "codesign --force --deep --sign - " & quoteShell(app)
  echo "Built ", app
