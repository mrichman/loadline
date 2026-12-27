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
    # GUI subsystem, so no console window opens next to the app...
    nimc(releaseFlags & " --app:gui", "build/loadline.exe")
    # ...and the same program as a console app for --tui, --serve and --dump.
    nimc(releaseFlags & " --app:console", "build/loadline-cli.exe")
  else:
    nimc(releaseFlags, "build/loadline")
    when defined(macosx): exec "strip -x build/loadline"

task dump, "Print one JSON snapshot of the system stats (no window)":
  nimc("", "build/loadline_debug")
  exec "build" / "loadline_debug".toExe & " --dump"

const tests = ["tsysinfo", "tsensors", "tnative", "ttraytext", "tpanel", "tmetrics", "ttuiview",
               "tprocactions", "tprocdetails", "tports", "tfuzz"]

task test, "Run the unit tests":
  for t in tests: exec "nim c -r --hints:off tests" / t & ".nim"

task testIntel, "macOS: run the unit tests as an Intel program (under Rosetta on Apple silicon)":
  # Some of Apple's constants and calling conventions differ there.
  for t in tests:
    exec "nim c -r --hints:off --cpu:amd64 --passC:'-arch x86_64' --passL:'-arch x86_64'" &
         " --nimcache:build/nimcache_intel_" & t & " --out:build/" & t & "_intel tests/" & t & ".nim"

task safety, "macOS and Linux: run the unit tests with memory and undefined-behavior checks":
  # AddressSanitizer needs the C allocator to see every allocation, and wants
  # to report crashes itself.
  const checks = "-fsanitize=address,undefined -fno-sanitize-recover=undefined -fno-omit-frame-pointer" &
    # On x86, GCC's own null check takes the address of a thread-local variable
    # for null at times. AddressSanitizer still catches real null accesses.
    (when defined(linux): " -fno-sanitize=null" else: "")
  # GTK and the GPU libraries keep memory until the process exits.
  putEnv("ASAN_OPTIONS", "detect_leaks=0")
  for t in tests:
    # The random data has to be safe without Nim's own bounds checks too.
    let mode = if t == "tfuzz": " -d:danger" else: ""
    exec "nim c -r --hints:off --debugger:native -d:useMalloc -d:noSignalHandler" & mode &
         " --passC:'" & checks & "' --passL:'" & checks & "'" &
         " --nimcache:build/nimcache_safety_" & t & " --out:build/" & t & "_safety tests/" & t & ".nim"

task webview2, "Windows: download WebView2.h into vendor/webview2/":
  # The header ships in Microsoft's WebView2 SDK NuGet package (a zip file).
  const
    ver = "1.0.2903.40"
    url = "https://www.nuget.org/api/v2/package/Microsoft.Web.WebView2/" & ver
    headers = "vendor/webview2/pkg/build/native/include"
  mkDir "vendor/webview2/pkg"
  when defined(windows):
    # curl.exe and tar.exe (bsdtar, which also reads zip files) ship with
    # Windows 10 and later. They are named by full path because Git for
    # Windows can put a GNU tar without zip support first on PATH. PowerShell's
    # Expand-Archive is avoided: run from PowerShell 7, Windows PowerShell
    # loads 7's copy of the module and fails.
    let sys = getEnv("SystemRoot", "C:\\Windows") / "System32"
    exec quoteShell(sys / "curl.exe") & " -sSfL -o vendor/webview2/webview2.zip " & url
    exec quoteShell(sys / "tar.exe") &
         " -xf vendor/webview2/webview2.zip -C vendor/webview2/pkg build/native/include"
  else:
    exec "curl -sSfL -o vendor/webview2/webview2.zip " & url
    exec "unzip -oq vendor/webview2/webview2.zip 'build/native/include/*' -d vendor/webview2/pkg"
    # For cross-compiling with MinGW on a case-sensitive file system:
    # WebView2.h includes "EventToken.h", MinGW ships <eventtoken.h>.
    writeFile "vendor/webview2/EventToken.h", "#include <eventtoken.h>\n"
  for f in listFiles(headers):
    if f.endsWith(".h"): cpFile f, "vendor/webview2" / f.extractFilename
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
