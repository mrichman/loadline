# Loadline task runner. `just` lists the recipes.
# The build logic lives in loadline.nimble; these recipes wrap it and add
# development helpers.

[windows]
set shell := ["powershell.exe", "-NoLogo", "-NoProfile", "-Command"]

# List recipes
default:
    @just --list --unsorted

# Debug build with the web inspector enabled, then run it
dev:
    nimble dev

# Optimized binary in build/
release:
    nimble release

# Build an optimized binary and run it
run: release
    ./build/loadline

# Unit tests for the system-stats backend (no window needed)
test:
    nimble test

# Unit tests with memory and undefined-behavior checks (AddressSanitizer, UBSan)
[unix]
safety:
    nimble safety

# macOS: unit tests as an Intel program
[macos]
test-intel:
    nimble testIntel

# Print one JSON snapshot of the system stats and exit
dump:
    nimble dump

# macOS: build the app with Nimony, the compiler for Nim 3, into build/loadline-nimony
[macos]
nimony:
    nimony c -d:release --nimcache:build/nimcache_nimony -o:build/loadline-nimony src/loadline.nim

# Terminal dashboard (q quits)
[unix]
tui: release
    ./build/loadline --tui

# Terminal dashboard (q quits)
[windows]
tui: release
    ./build/loadline-cli.exe --tui

# Prometheus metrics at http://127.0.0.1:9100/metrics (Ctrl-C stops)
[unix]
serve addr="127.0.0.1:9100": release
    ./build/loadline --serve:{{ addr }}

# Prometheus metrics at http://127.0.0.1:9100/metrics (Ctrl-C stops)
[windows]
serve addr="127.0.0.1:9100": release
    ./build/loadline-cli.exe --serve:{{ addr }}

# Check the code for macOS, Linux and Windows from this machine. The tests are
# compiled to C, as some errors only show up then.
check:
    nim check --hints:off --os:macosx tests/tsysinfo.nim
    nim c --compileOnly --hints:off --os:linux --nimcache:build/check_linux_tsysinfo tests/tsysinfo.nim
    nim c --compileOnly --hints:off --os:windows --nimcache:build/check_windows_tsysinfo tests/tsysinfo.nim
    nim c --compileOnly --hints:off --os:windows --nimcache:build/check_windows_tsensors tests/tsensors.nim
    nim c --compileOnly --hints:off --os:linux --nimcache:build/check_linux_tnative tests/tnative.nim
    nim c --compileOnly --hints:off --os:windows --nimcache:build/check_windows_tnative tests/tnative.nim
    nim check --hints:off --os:linux src/loadline/tui.nim
    nim check --hints:off --os:windows src/loadline/tui.nim
    nim c --compileOnly --hints:off --os:linux --nimcache:build/check_linux_tprocactions tests/tprocactions.nim
    nim c --compileOnly --hints:off --os:windows --nimcache:build/check_windows_tprocactions tests/tprocactions.nim
    nim c --compileOnly --hints:off --os:linux --nimcache:build/check_linux_tports tests/tports.nim
    nim c --compileOnly --hints:off --os:windows --nimcache:build/check_windows_tports tests/tports.nim
    nim c --compileOnly --hints:off --os:linux --nimcache:build/check_linux_tprocdetails tests/tprocdetails.nim
    nim c --compileOnly --hints:off --os:windows --nimcache:build/check_windows_tprocdetails tests/tprocdetails.nim
    nim c --compileOnly --hints:off --os:linux --nimcache:build/check_linux_tfuzz tests/tfuzz.nim
    nim c --compileOnly --hints:off --os:windows --nimcache:build/check_windows_tfuzz tests/tfuzz.nim
    nim check --hints:off src/loadline.nim
    nim check --hints:off tools/make_icon.nim
    nim check --hints:off tools/make_lockup.nim
    nim check --hints:off tools/preview.nim

# Regenerate src/ui/api.d.ts from the {.api.}/{.jsEvent.} procs
[unix]
api-types: release
    ./build/loadline --api-types > src/ui/api.d.ts

# Fail if src/ui/api.d.ts is out of date with the Nim procs
[unix]
api-types-check: release
    ./build/loadline --api-types | diff -u src/ui/api.d.ts - || (echo "src/ui/api.d.ts is stale: run 'just api-types'" >&2; exit 1)

# Roughly what CI runs: type-check, tests, release build, headless smoke test
[unix]
ci: check test release api-types-check
    ./build/loadline --dump

# macOS: universal (arm64 + x86_64) "Loadline.app" in dist/
[macos]
bundle:
    nimble bundle

# macOS: build the app bundle and open it
[macos]
open: bundle
    @open "dist/Loadline.app" || (echo "If Loadline is running as administrator, quit it first (Cmd-Q in its window)." >&2; exit 1)

# macOS: zip the app bundle for sharing (dist/Loadline-macOS.zip)
[macos]
zip: bundle
    ditto -c -k --keepParent "dist/Loadline.app" dist/Loadline-macOS.zip

# Windows (or cross-compiling): download WebView2.h into vendor/webview2/
webview2:
    nimble webview2

# Serve src/ui with mock data for UI work in a normal browser
preview port="8000":
    nim r --hints:off tools/preview.nim {{ port }}

# Regenerate assets/icon.svg, icon.png, icon.ico and AppIcon.icns
icon:
    nim r --hints:off -d:release tools/make_icon.nim

# Regenerate assets/lockup.svg and lockup-dark.svg (needs the Inter font installed)
lockup:
    nim r --hints:off tools/make_lockup.nim

# Remove build output
[unix]
clean:
    rm -rf build dist

# Remove build output
[windows]
clean:
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue build, dist
