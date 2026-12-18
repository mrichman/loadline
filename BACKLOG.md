# Backlog

Ideas for taking Loadline from a solid demo to a first-class Nim desktop app,
roughly in priority order. Numbers are stable IDs, so issues and commits can
refer to them ("backlog #4").

Status: **in progress** · planned (no marker) · **done**

## Close the real gaps

### 1. Verify on real Windows and run CI

The Windows clock speed (PDH "% Processor Performance"), core types
(`GetLogicalProcessorInformationEx`) and the Win32 menu bar have only been
cross-compiled and run under Wine. `.github/workflows/build.yml` has never run.

- Run the app on Windows 10 and 11 hardware, ideally including a hybrid Intel
  CPU (12th gen or later) to check the E/P grouping.
- Push and get the three-OS workflow green.

### 2. Windows executable icon and manifest — **done**

The `.exe` currently has the generic application icon. Add a resource file
with `assets/icon.ico` and an application manifest (per-monitor DPI
awareness, Common Controls v6, UTF-8 code page, supported OS list), compiled
with `windres` and linked into every Windows build, cross-compiled or native.

Done in `src/loadline/winres.nim`: the `.rc` (icon as resource 32512, which
webview loads for the window, plus the manifest and VERSIONINFO from
`appinfo.nim`) is generated and compiled at compile time and linked with
`{.link.}`. Checked with `wrestool` on a cross-compiled exe; still to see on
real Windows (#1).

### 3. Sample on a background thread — **done**

Sampling runs on the UI thread when the page asks for it, so a slow sample
(thousands of processes) can make the UI stutter. Move it to a sampler thread
that pushes each snapshot to the UI with `webview_dispatch`. The UI stops
polling, and samples keep flowing while the window is hidden (needed by #7).

Done in `src/loadline/sampling.nim`: the snapshot moves to the UI thread in a
shared-heap box (`createShared` + `move`), so nothing is copied or shared;
interval and pause are atomics the page sets through `setUiState`.

## Showcase what Nim does best

### 4. Macro-generated, typed JS bridge — **done**

Replace hand-written `expose` calls and hand-built JSON with:

- an `{.api.}` pragma on ordinary Nim procs;
- a macro that registers each one as `window.__ll_<name>` and converts
  arguments and results to and from JSON based on their Nim types;
- a TypeScript declaration file (`src/ui/api.d.ts`) generated from the same
  types at compile time, so the UI gets typed access and a test catches drift.

Typed snapshot objects (`Snapshot`, `CpuSnapshot`, ...) replace the `%*{...}`
literals in `sysinfo.nim`.

Done in `src/loadline/bridge.nim`: `{.api.}` (page → Nim, returns a promise)
and `{.jsEvent.}` (Nim → page, body generated). `loadline --api-types` prints
the declarations; `just api-types` rewrites `src/ui/api.d.ts`, and `just ci`
and the Linux CI job fail when it is stale.

### 5. UI written in Nim (Karax) — optional

Compile the front end with Nim's JavaScript backend so the backend and UI share
types directly. Large rewrite of `app.js`; only worth it once #4 has settled
the API.

### 6. More front ends on the same backend — **done**

- `loadline --tui`: terminal dashboard (e.g. illwill).
- `loadline --serve :9100`: Prometheus metrics endpoint with
  `std/asynchttpserver`.

Both are cheap because the sampler is already independent of the UI.

Done:

- **`--tui`** (`tui.nim`, `tuiview.nim`): plain ANSI escape codes instead of
  illwill, so there's still no dependency. It handles resizes, Ctrl-C and
  `NO_COLOR`.
- **`--serve`** (`serve.nim`, `metrics.nim`): Prometheus naming conventions,
  loopback by default, checked with `promtool` in CI.
- **Windows:** the release build adds `loadline-cli.exe`, a console build for
  these modes, because the GUI exe has no console.

Follow-ups:

- A process detail view and process filter in the TUI.
- Per-interface network and per-process metrics behind a flag (high cardinality).
- A Grafana dashboard JSON in `tools/`.

## Features

### 7. Menu bar / tray mode — **done**

A live CPU reading in the macOS menu bar, the Windows notification area and a
Linux app indicator, with a menu showing CPU, memory, GPU and network at a
glance, plus Show / Pause / Quit. Optionally keep running when the window is
closed, and reopen it from the tray.

Done: `src/loadline/tray.nim` with `native/tray_macos.m` (NSStatusItem; the
app leaves the Dock while the window is closed), `tray_windows.c`
(`Shell_NotifyIconW`, tooltip with CPU and memory) and `tray_gtk.c`
(AppIndicator, loaded with `dlopen` so it stays optional). Off by default; a
setting turns it on. Follow-ups:

- Windows: draw the CPU load into the icon itself (it has no text next to it).
- Linux: GNOME shows AppIndicators only with the AppIndicator extension.
- A `--background` flag to start with only the icon (e.g. at login).

### 8. Power draw on Apple Silicon

IOReport's energy-model channels give CPU, GPU and package power in watts. The
app already uses IOReport for clock speeds.

### 9. Process actions — **done** (except network I/O)

Quit and force-quit, reveal in Finder / Explorer, a process tree view, and
per-process disk and network I/O.

Done in `src/loadline/procactions.nim` (with `native/process_macos.m`) and the
process card:

- **Quit** asks the program to exit, so it can save its work or decline. On
  macOS an app gets an AppKit terminate request and other processes get
  `SIGTERM`. On Windows Loadline posts `WM_CLOSE` to the process's windows; a
  program with no window is told to use Force Quit. On Linux it sends `SIGTERM`.
- **Force Quit** sends `SIGKILL`, or calls `TerminateProcess` on Windows.
- Both ask first. They refuse PID 0 and 1, the Windows System process (PID 4)
  and Loadline itself. They also refuse a PID that now belongs to a different
  program than the row showed.
- **Reveal** selects the program in Finder (the `.app` bundle for apps), in
  Explorer, or through the `org.freedesktop.FileManager1` D-Bus interface,
  falling back to opening the folder.
- **Tree view:** List/Tree toggle, collapsible, and a filter keeps matching
  rows' ancestors.
- **Disk column:** read + write per second, with a tooltip that splits them.
  - macOS: `proc_pid_rusage`.
  - Linux: `/proc/<pid>/io`, so only your own processes unless run as root.
  - Windows: `GetProcessIoCounters`, which counts all I/O (files, network
    and devices); the column header's tooltip says so there.
- Right-click menu and keyboard shortcuts (↑/↓, Delete, ⌥/Shift+Delete, Esc).

Not done: **per-process network I/O.** No OS offers it to an unprivileged app
through a public API:

- macOS needs the private NetworkStatistics framework, which `nettop` uses.
- Linux needs eBPF or netlink socket accounting with root or `CAP_NET_ADMIN`.
- Windows needs ETW kernel network events with administrator rights. (Its
  `GetPerTcpConnectionEStats` covers TCP only and needs admin to turn on.)

Follow-ups:

- Per-process network I/O through an optional privileged helper.
- Disk I/O in the TUI's process table.
- Process detail panel: command line, user, start time, open files.

### 10. History, export and alerts

Selectable ranges (5 min / 1 h / 24 h) with downsampled storage, CSV and JSON
export, and alerts at user-set thresholds (e.g. CPU above 90% for a minute).

## Shipping and quality

### 11. Distribution and updates

- macOS: Developer ID signing and notarization.
- Windows: MSIX or Inno Setup installer.
- Linux: AppImage or Flatpak.
- Auto-update with Sparkle (macOS) and WinSparkle (Windows).

### 12. Quality gates in CI

- AddressSanitizer or valgrind run of the sampler.
- Randomized-input tests for the `/proc` and sysfs parsers.
- A self-overhead budget (Loadline under 1% CPU), also shown in the app.
- Browser-driven UI tests against the mock backend.
- API docs with `nim doc`, published to GitHub Pages.

### 13. Accessibility and localization

Screen-reader announcements for live values, full keyboard navigation of the
core tiles and the process table, and translatable UI strings.
