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

# Type-check the stats backend for macOS, Linux and Windows from this machine
check:
    nim check --hints:off --os:macosx tests/tsysinfo.nim
    nim check --hints:off --os:linux tests/tsysinfo.nim
    nim check --hints:off --os:windows tests/tsysinfo.nim
    nim check --hints:off --os:windows tests/tsensors.nim
    nim check --hints:off --os:linux tests/tnative.nim
    nim check --hints:off --os:windows tests/tnative.nim
    nim check --hints:off --os:linux src/loadline/tui.nim
    nim check --hints:off --os:windows src/loadline/tui.nim
    nim check --hints:off --os:linux tests/tprocactions.nim
    nim check --hints:off --os:windows tests/tprocactions.nim
    nim check --hints:off --os:linux tests/tports.nim
    nim check --hints:off --os:windows tests/tports.nim
    nim check --hints:off --os:linux tests/tprocdetails.nim
    nim check --hints:off --os:windows tests/tprocdetails.nim
    nim check --hints:off --os:linux tests/tfuzz.nim
    nim check --hints:off --os:windows tests/tfuzz.nim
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
    open "dist/Loadline.app"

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
