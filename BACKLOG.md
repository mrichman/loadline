# Backlog

Ideas for taking Loadline from a solid demo to a first-class Nim desktop app.
Numbers are stable IDs, so issues and commits can refer to them ("backlog #4").
New items take the next free number.

## Priorities

P1 = next up, P2 = soon, P3 = when there's time. Size is a rough guess:
S = a day or so, M = a few days, L = a week or more.

| Rank | #   | Item                                              | Pri | Size | Why this position                                                                                  |
| ---- | --- | ------------------------------------------------- | --- | ---- | -------------------------------------------------------------------------------------------------- |
| 1    | 1   | Verify on real Windows hardware                   | P1  | S    | CI runs the tests on Windows Server, but nobody has used the window, tray or menus on a real PC.   |
| 2    | 21  | Try the relaunch as administrator on each OS      | P1  | S    | It needs a password, so no test covers it. The web view may not work as root on macOS.             |
| 3    | 11  | Distribution and updates                          | P1  | L    | Without signing and installers, people can't install it easily. Start with macOS notarization.     |
| 4    | 12  | Quality gates in CI                               | P2  | M    | Sanitizers and random-data tests are in. Left: an overhead budget, UI tests, published docs.       |
| 5    | 10  | History, export and alerts                        | P2  | L    | The largest gap compared with other system monitors. Alerts can come first, on their own.          |
| 6    | 8   | Power draw and battery                            | P2  | S    | Small on Apple silicon: IOReport is already wired up for clock speeds. A visible feature.          |
| 7    | 17  | `--background` flag                               | P2  | S    | Small. Pairs with the installers in #11 (start at login with only the tray icon).                  |
| 8    | 13  | Accessibility and localization                    | P2  | M    | Needed before a wide release. Easier while the UI is still small.                                  |
| 9    | 16  | Windows tray: CPU load drawn in the icon          | P3  | S    | The Windows tray icon has no text beside it, so it shows no live value at the moment.              |
| 10   | 22  | Global keyboard shortcut                          | P3  | S    | Opens Loadline from anywhere. Most useful together with #17.                                       |
| 11   | 14  | TUI: process detail, filter and disk I/O          | P3  | M    | Brings the TUI closer to the GUI. The data is ready in `procdetails.nim` and `ports.nim`.          |
| 12   | 15  | Grafana dashboard JSON                            | P3  | S    | Cheap, and it makes `--serve` usable out of the box.                                               |
| 13   | 20  | Per-interface and per-process Prometheus metrics  | P3  | M    | Useful, but high cardinality. Off by default behind a flag.                                        |
| 14   | 18  | Per-process network I/O                           | P3  | L    | Needs admin rights or private APIs. Relaunching as administrator (#21) is a first step.            |
| 15   | 5   | UI written in Nim (Karax)                         | P3  | L    | Optional. A large rewrite whose benefit is mostly internal.                                        |

## Planned

### 1. Verify on real Windows

CI (`.github/workflows/build.yml`) builds Loadline on Windows Server 2025 and
runs the tests there, including the ones that drive the menu bar and tray icon
on a hidden window. Nobody has yet used the app itself on a Windows PC.

- Run it on Windows 10 and 11, ideally including a hybrid Intel CPU (12th gen
  or later) to check the clock speed and E/P grouping.
- Look at the window, menus, tray icon and tooltip (#7), and the executable
  icon and high-DPI scaling (#2).
- Try the process actions (#9), command lines and ports (#23), the details
  panel (#19) and the UAC relaunch (#21).

### 5. UI written in Nim (Karax) — optional

Compile the front end with Nim's JavaScript backend so the backend and UI share
types directly. Large rewrite of `app.js`; only worth it once #4 has settled
the API.

### 8. Power draw and battery

- Apple silicon: IOReport's energy-model channels give CPU, GPU and package
  power in watts. The app already uses IOReport for clock speeds.
- Other hardware, where it's readable: Linux's RAPL counters (root only on most
  distributions) and NVML for NVIDIA GPUs.
- Laptops: battery level, health and time left.

### 10. History, export and alerts

- Alerts: a system notification when CPU, memory, disk space or temperature
  stays past a user-set limit (e.g. CPU above 90% for a minute). They need no
  stored history, so they can come first.
- Selectable ranges (5 min / 1 h / 24 h) with downsampled storage.
- CSV and JSON export.

### 11. Distribution and updates

- macOS: Developer ID signing and notarization.
- Windows: MSIX or Inno Setup installer.
- Linux: AppImage or Flatpak.
- Auto-update with Sparkle (macOS) and WinSparkle (Windows).

### 12. Quality gates in CI

Done so far:

- `nimble safety` runs the tests with AddressSanitizer and UBSan on macOS and
  Linux.
- `tests/tfuzz.nim` feeds random and damaged data to the parsers of what the OS
  returns. It found a misaligned read in the Windows CPU code.
- `nimble testIntel` runs the tests as an Intel program on macOS.

Left:

- A self-overhead budget (Loadline under 1% CPU), also shown in the app.
- Browser-driven UI tests against the mock backend.
- Leak checks on Linux, which `nimble safety` leaves off because GTK and the
  GPU libraries keep memory until exit.
- API docs with `nim doc`, published to GitHub Pages.

### 13. Accessibility and localization

Screen-reader announcements for live values, full keyboard navigation of the
core tiles and the process table, and translatable UI strings.

### 14. TUI: process detail, filter and disk I/O

From #6 and #9: a process detail view, a process filter, and the disk I/O
column in the TUI's process table. Command lines and ports (#23) could follow.

### 15. Grafana dashboard JSON

From #6: a ready-made dashboard for the `--serve` metrics in `tools/`.

### 16. Windows tray: CPU load drawn in the icon

From #7: the Windows notification area shows no text next to the icon, so
draw the current CPU load into the icon itself.

### 17. `--background` flag

From #7: start with only the tray icon and no window, e.g. at login.

### 18. Per-process network I/O

From #9. No OS offers per-process network I/O to an unprivileged app
through a public API:

- macOS needs the private NetworkStatistics framework, which `nettop` uses.
- Linux needs eBPF or netlink socket accounting with root or `CAP_NET_ADMIN`.
- Windows needs ETW kernel network events with administrator rights. (Its
  `GetPerTcpConnectionEStats` covers TCP only and needs admin to turn on.)

The macOS network panel already runs `nettop` while it's open. For the process
list, either collect it only while running as administrator (#21), or add an
optional privileged helper that hands it to the app.

### 20. Per-interface and per-process Prometheus metrics

From #6: per-interface network and per-process metrics for `--serve`, behind
a flag because of their high cardinality.

### 21. Try the relaunch as administrator on each OS

Built in `src/loadline/elevate.nim`: _Show all…_ above the process list, a menu
item, a button in Settings, and `loadline --admin`. The tests cover everything
up to the password dialog, and that root writes the settings file with the
user's rights. Still to try by hand:

- macOS: that the window works as root. If the web view stays blank, keep the
  app unprivileged and read the data in a small helper that runs as root.
- Linux: `pkexec` on X11 and on Wayland.
- Windows: UAC, and that the new copy can open the web view's data folder.

Known limitation: on Linux, an elevated Loadline can't open the file manager
(it would run as root too), so it gives the program's path instead.

### 22. Global keyboard shortcut

A user-set key that shows or hides the window from any app: Carbon hot keys on
macOS, `RegisterHotKey` on Windows, the GlobalShortcuts portal on Linux.

## Done

### 2. Windows executable icon and manifest

The `.exe` currently has the generic application icon. Add a resource file
with `assets/icon.ico` and an application manifest (per-monitor DPI
awareness, Common Controls v6, UTF-8 code page, supported OS list), compiled
with `windres` and linked into every Windows build, cross-compiled or native.

Done in `src/loadline/winres.nim`: the `.rc` (icon as resource 32512, which
webview loads for the window, plus the manifest and VERSIONINFO from
`appinfo.nim`) is generated and compiled at compile time and linked with
`{.link.}`. Checked with `wrestool` on a cross-compiled exe; still to see on
real Windows (#1).

### 3. Sample on a background thread

Sampling runs on the UI thread when the page asks for it, so a slow sample
(thousands of processes) can make the UI stutter. Move it to a sampler thread
that pushes each snapshot to the UI with `webview_dispatch`. The UI stops
polling, and samples keep flowing while the window is hidden (needed by #7).

Done in `src/loadline/sampling.nim`: the snapshot moves to the UI thread in a
shared-heap box (`createShared` + `move`), so nothing is copied or shared;
interval and pause are atomics the page sets through `setUiState`.

### 4. Macro-generated, typed JS bridge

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

### 6. More front ends on the same backend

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

Follow-ups moved to #14, #15 and #20.

### 7. Menu bar / tray mode

A live CPU reading in the macOS menu bar, the Windows notification area and a
Linux app indicator, with a menu showing CPU, memory, GPU and network at a
glance, plus Show / Pause / Quit. Optionally keep running when the window is
closed, and reopen it from the tray.

Done: `src/loadline/tray.nim` with `native/tray_macos.nim` (NSStatusItem; the
app leaves the Dock while the window is closed), `tray_windows.nim`
(`Shell_NotifyIconW`, tooltip with CPU and memory) and `tray_gtk.nim`
(AppIndicator, loaded at run time so it stays optional). Off by default; a
setting turns it on.

On macOS the menu bar shows CPU, RAM, SSD and network readings (chosen in
Settings), and clicking one opens a panel with its details
(`native/panel_macos.nim`, contents in `panel.nim`).

Known limitation: GNOME shows AppIndicators only with the AppIndicator
extension. Follow-ups moved to #16 and #17.

### 9. Process actions

Quit and force-quit, reveal in Finder / Explorer, a process tree view, and
per-process disk and network I/O.

Done in `src/loadline/procactions.nim` and the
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

Per-process network I/O was left out; see #18. Other follow-ups moved to #14
and #19.

### 19. Process detail panel

Command line, user, start time and open files for the selected process.

Done in `src/loadline/procdetails.nim` and a panel beside the process list,
which also shows CPU and memory history, parent, threads, program, folder, open
ports and connections. It is read only while the panel is open.

Known limitation: Windows has no public API for another process's working folder
or the names of its open files, so those are left out there.

### 23. Command lines, open ports and full names in the process list

Done:

- **Command line** (`cmdline.nim`) and **Ports** (`ports.nim`) add a line to
  each process, and the filter searches them, so `8080` finds what uses that
  port. Command lines can hold secrets, so they stay out of `--dump` and
  `--serve`.
- **Full names** (`procname.nim`): macOS cuts process names at 31 bytes and
  Linux at 15; the rest comes from the program's path.
- The process card can fill the whole window.

### 24. Native code and tools in Nim

Done: the sensors, menus, tray icon and macOS panels, which were C and
Objective-C, and the icon, lockup and preview tools, which were Python. On macOS
the Objective-C runtime is called through a small macro
(`platform/objc.nim`). The only C++ left is the vendored webview library.
