## Loadline – a cross-platform system monitor built with Nim and the
## operating system's native web view.
##
## The Nim side owns everything that touches the OS (stats, settings file,
## window chrome, menus). The UI in `src/ui/` is plain HTML/CSS/JS, embedded
## into the binary at compile time.
##
## The two sides talk through typed procs (see `loadline/bridge.nim`):
##
## * page → Nim: procs marked `{.api.}` below, called as `window.__ll_<name>()`
## * Nim → page: procs marked `{.jsEvent.}`, which call `window.<name>()`
##
## A worker thread (`loadline/sampling.nim`) takes the samples and pushes each
## one to the page with `llOnSample`, and to the tray icon when that is on.
## `src/ui/api.d.ts` holds the TypeScript types generated from these procs
## (`loadline --api-types`).
##
## The same sampler also feeds two windowless front ends: `--tui`, a terminal
## dashboard (`loadline/tui.nim`), and `--serve`, Prometheus metrics over HTTP
## (`loadline/serve.nim`).
##
## Nimony, the compiler for Nim 3, builds it too, on macOS only and without
## `--api-types`: `just nimony`.

when defined(nimony):
  {.feature: "v2".}
  import std/[compilation, dirs, paths, syncio]
  import loadline/[nimony_bridge, nimony_threads]
  import loadline/platform/nimony_posix except close
  {.pragma: mayRaise, raises.}
  const appType = "console"
else:
  import std/typedthreads
  import loadline/[bridge, winres]
  {.pragma: mayRaise.}

import std/[os, parseopt, strutils]
import loadline/[appinfo, compat, webview, sysinfo, sampling, nativetheme, menu, tray,
                traytext, panel, netinfo, tui, serve, procactions, cmdline, ports, procdetails,
                elevate]

const
  # Paths from the folder of this file, with "/" on every OS.
  iconPng = staticRead("../assets/icon.png")
  # The UI is inlined into one HTML document at compile time: no files to
  # ship next to the binary and no local web server. index.html links its
  # CSS/JS normally, so it also opens in a browser (with mock data) for UI work.
  indexHtml = staticRead("ui/index.html")
    .replace("""<link rel="stylesheet" href="styles.css">""",
             "<style>\n" & staticRead("ui/styles.css") & "</style>")
    .replace("""<script src="charts.js"></script>""",
             "<script>\n" & staticRead("ui/charts.js") & "</script>")
    .replace("""<script src="app.js"></script>""",
             "<script>\n" & staticRead("ui/app.js") & "</script>")

when "href=\"styles.css\"" in indexHtml or "src=\"app.js\"" in indexHtml:
  {.error: "UI inlining failed".}

const platformName =
  when defined(macosx): "macos"
  elif defined(windows): "windows"
  else: "linux"

type
  AppMeta = object
    name, version, nim, platform: string
    tray: bool                    ## a tray / menu bar icon is possible here
    admin: bool                   ## running with administrator rights
    canElevate: bool              ## and if not, can be relaunched with them

  TempUnit = enum
    tuCelsius = "C", tuFahrenheit = "F"

  Settings = object
    ## Saved as JSON in the user's config folder.
    theme: ThemeMode
    interval: int                 ## ms between samples
    tempUnit: Option[TempUnit]    ## none: the page picks one from the locale
    tray: bool                    ## icon in the menu bar / tray; closing hides the window
    trayItems: TrayItems          ## the readings it shows
    showCommands: bool            ## command lines in the process list
    showPorts: bool               ## and open ports

  UiState = object
    ## What the page tells Nim whenever it changes: drives the sampler, the
    ## check marks in the native menus and the tray icon.
    theme: ThemeMode
    interval: int
    paused: bool
    tray: bool
    trayItems: TrayItems
    tempUnit: TempUnit            ## resolved: the saved choice or the locale's

const defaultSettings = Settings(theme: tmSystem, interval: 1000,
                                 trayItems: TrayItems(cpu: true, ram: true, ssd: true, net: true))

var
  ui = UiState(theme: tmSystem, interval: 1000, tempUnit: tuCelsius,
               trayItems: defaultSettings.trayItems)
  traySnap: Option[Snapshot]      # latest, with only the busiest processes, for redraws
  topMem, topDisk: seq[ProcSnapshot]   # and those using the most memory and disk I/O
  # For the menu bar's panels, oldest first: % and bytes/s.
  cpuHistory, ramHistory, readHistory, writeHistory, rxHistory, txHistory: seq[float]
  netNow: NetInfo

var view: Webview

# ---------------------------------------------------------------- settings

proc settingsPath*(): string =
  ## ~/Library/Application Support on macOS, %APPDATA% on Windows,
  ## $XDG_CONFIG_HOME (~/.config) on Linux.
  let home = if settingsHome().len > 0: settingsHome() else: getHomeDir()
  let base = when defined(macosx): home / "Library" / "Application Support"
             else: (if settingsHome().len > 0: home / ".config" else: getConfigDir())
  base / AppName / "settings.json"

# ---------------------------------------------------------------- page → Nim

proc appInfo(): AppMeta {.api.} =
  AppMeta(name: AppName, version: AppVersion, nim: NimVersion, platform: platformName,
          tray: trayAvailable(), admin: isAdmin(), canElevate: canElevate())

proc systemInfo(): SystemInfo {.api.} = readSystemInfo()

proc loadSettings(): Settings {.api.} =
  result = defaultSettings
  try:
    # Onto the defaults, so settings newer than the file keep theirs.
    when defined(nimony):
      var text = ""
      withSettingsRights: text = readFile(settingsPath())
      var saved = parseJson(text)
      readOnto(saved.root, result)
    else:
      var saved: JsonNode
      withSettingsRights: saved = parseFile(settingsPath())
      result.fromJson(saved, Joptions(allowExtraKeys: true, allowMissingKeys: true))
    if result.interval <= 0: result.interval = defaultSettings.interval
  except CatchableError:
    result = defaultSettings   # first run or unreadable file

proc writeSettings(settings: Settings) {.mayRaise.} =
  withSettingsRights:
    createDir(when defined(nimony): path(settingsPath().parentDir) else: settingsPath().parentDir)
    writeFile(settingsPath(), when defined(nimony): settings.toJs else: settings.toJs.pretty)

proc saveSettings(settings: Settings) {.api.} =
  when defined(nimony):
    try: writeSettings(settings)
    except CatchableError as e: stderr.writeLine "can't save the settings: " & errorText(e)
  else: writeSettings(settings)

proc setNativeTheme(mode: ThemeMode; dark: bool) {.api.} =
  applyNativeTheme(view.nativeWindow, mode, dark)

proc refreshTray() =
  ## Redraws the icon's text from the latest sample and the current settings.
  if not trayEnabled(): return
  if traySnap.isNone:
    updateTray("", AppName, [], [], ui.paused)
  else:
    let s = traySnap.get
    updateTray(trayTitle(s, ui.trayItems), trayTooltip(AppName, s, ui.trayItems),
               trayCells(s, ui.trayItems), trayLines(s, fahrenheit = ui.tempUnit == tuFahrenheit), ui.paused)
    updatePanel(pkCpu, cpuPanel(s, cpuHistory, fahrenheit = ui.tempUnit == tuFahrenheit))
    updatePanel(pkRam, ramPanel(s, ramHistory, topMem))
    updatePanel(pkDisk, diskPanel(s, writeHistory, readHistory, topDisk,
                                  fahrenheit = ui.tempUnit == tuFahrenheit))
    updatePanel(pkNet, netPanel(s, txHistory, rxHistory, netNow))

proc setUiState(state: UiState) {.api.} =
  ui = state
  configureSampler(state.interval, state.paused)
  updateMenu($state.theme, state.interval, state.paused)
  setTrayEnabled(state.tray and trayAvailable())
  setNetProbe(trayEnabled() and state.trayItems.net and not state.paused)
  refreshTray()

proc quitProcess(pid: int; name: string; force: bool): ActionResult {.api.} =
  ## Quit (ask it to exit) or Force Quit. `name` must still match the PID.
  requestQuit(pid, name, force)

proc revealProcess(pid: int; name: string): ActionResult {.api.} =
  ## Shows the process's program file in Finder / Explorer / the file manager.
  showProgramFile(pid, name)

proc processCommands(pids: seq[int]): seq[string] {.api.} =
  ## The full command line of each process, "" where it can't be read.
  commandLines(pids)

proc processPorts(pids: seq[int]): seq[OpenPort] {.api.} =
  ## The TCP and UDP ports these processes have open.
  openPorts(pids)

proc processDetails(pid: int; name: string): ProcessDetails {.api.} =
  ## For the details panel. `name` must still match the PID.
  readDetails(pid, name)

proc askForAdmin()

proc relaunchAsAdmin() {.api.} =
  ## Asks for administrator rights; `llElevation` reports how that went.
  askForAdmin()

# ---------------------------------------------------------------- Nim → page

proc llOnSample(snapshot: Snapshot) {.jsEvent.} = discard
  ## A new sample, pushed by the sampler thread.

proc llCommand(command: string) {.jsEvent.} = discard
  ## A native menu command: "settings", "pause", "theme:dark", ...

proc llElevation(outcome: Elevation; message: string) {.jsEvent.} = discard
  ## How `relaunchAsAdmin` went. This copy exits right after "elStarted".

when not defined(nimony):
  const apiTypes = apiTypeScript()

proc onSnapshot(snap: sink Snapshot) =
  ## Runs on the UI thread (the sampler dispatches it there).
  proc push(hist: var seq[float]; v: float) =
    if hist.len >= panelHistory: hist.delete(0)
    hist.add v
  cpuHistory.push snap.cpu.total
  ramHistory.push memPct(snap.mem)
  if snap.drive.isSome:
    readHistory.push snap.drive.get.readRate
    writeHistory.push snap.drive.get.writeRate
  rxHistory.push snap.net.rxRate
  txHistory.push snap.net.txRate
  netNow = currentNetInfo()
  for p in netNow.procs.mitems:   # nettop cuts names short
    for q in snap.procs:
      if q.pid == p.pid: p.name = q.name
  topMem = topByMemory(snap.procs)
  topDisk = topByDisk(snap.procs)
  traySnap = some Snapshot(uptime: snap.uptime, load: snap.load, cpu: snap.cpu, mem: snap.mem,
                           disks: snap.disks, drive: snap.drive, net: snap.net, gpus: snap.gpus,
                           procs: snap.procs[0 ..< min(panelProcs, snap.procs.len)])
  refreshTray()
  llOnSample(snap)

# The password dialog can stay open for minutes, so a thread waits for it.
type
  ElevationResult = tuple[outcome: Elevation, message: string]
  ElevationRequest = tuple[view: Webview, window: pointer]
var
  elevating: bool
  elevationThread: Thread[ElevationRequest]

proc onElevation(w: Webview; arg: pointer) {.cdecl.} =
  let r = fromShared(cast[ptr ElevationResult](arg))
  joinThread(elevationThread)
  elevating = false
  llElevation(r.outcome, r.message)
  if r.outcome == elStarted: view.terminate()   # the new copy is waiting for that

proc waitForPassword(arg: ElevationRequest) {.nimcall, gcsafe.} =
  arg.view.dispatch(onElevation, toShared(startAsAdmin(arg.window)))

proc askForAdmin() =
  if elevating or not canElevate(): return
  elevating = true
  createThread(elevationThread, waitForPassword, (view: view, window: view.nativeWindow))

proc onMenuCommand(cmd: MenuCommand) =
  ## Menu clicks arrive on the UI thread, so the page can be called directly.
  case cmd
  of mcSettings: llCommand("settings")
  of mcPause: llCommand("pause")
  of mcFind: llCommand("find")
  of mcThemeSystem: llCommand("theme:system")
  of mcThemeLight: llCommand("theme:light")
  of mcThemeDark: llCommand("theme:dark")
  of mcInterval500: llCommand("interval:500")
  of mcInterval1000: llCommand("interval:1000")
  of mcInterval2000: llCommand("interval:2000")
  of mcInterval5000: llCommand("interval:5000")
  of mcAdmin: askForAdmin()
  of mcQuit: view.terminate()
  of mcNone, mcAbout, mcShow: discard

# ---------------------------------------------------------------- main

proc dump() =
  ## Headless mode for scripts, CI and debugging without a display.
  var s = Sampler()
  discard s.sample()
  sleep 1000
  let sample = s.sample(topN = 10)
  when defined(nimony): echo "{\"system\":", readSystemInfo().toJs, ",\"sample\":", sample.toJs, "}"
  else: echo pretty(%*{"system": readSystemInfo().toJs, "sample": sample.toJs})

proc runApp(debug: bool) =
  view = newWebview(debug)
  defer: view.destroy()
  view.title = AppName
  view.setSize(960, 640, shMin)
  view.setSize(1280, 840, shNone)
  let settings = loadSettings()
  # Saved settings go in before the page loads, so the first paint already
  # has the right theme.
  view.addInitScript("window.__LL_PLATFORM__ = " & $platformName.toJs & ";" &
                     "window.__LL_SETTINGS__ = " & $settings.toJs & ";")
  bindApi(view)
  installMenu(view, AboutInfo(
    name: AppName, version: AppVersion, copyright: AppCopyright, license: AppLicense,
    iconPng: iconPng, offerAdmin: canElevate(),
    comments: "A cross-platform system monitor built with Nim " & NimVersion &
              " and the system web view."), onMenuCommand)
  installTray(view, AppName, iconPng, onMenuCommand)
  ui.trayItems = settings.trayItems
  setTrayEnabled(settings.tray and trayAvailable())   # before the page is up
  applyNativeTheme(view.nativeWindow, settings.theme, false)
  view.html = indexHtml
  startSampler(view, onSnapshot, settings.interval)
  startNetProbe(netPanelOpen)   # idle until setUiState turns it on
  view.run()
  stopSampler()
  stopNetProbe()
  removeTray()

const usage = AppName & " " & AppVersion & " - " & AppDescription & """


Usage: loadline [options]

  (no options)      open the window
  --tui             terminal dashboard (q quits)
  --serve[:ADDR]    Prometheus metrics at http://ADDR/metrics; ADDR is a port
                    or host:port, default 127.0.0.1:9100
  --admin           open the window with administrator rights, to see and quit
                    every user's processes; the system asks for the password
  --interval:MS     sampling interval for --tui and --serve
                    (default: the window's setting for --tui, 5000 for --serve)
  --dump            print one JSON snapshot and exit
  --debug           open the window with the web inspector enabled
  --api-types       print the TypeScript types of the Nim ⇄ page API
  --version         print the version
"""

proc defaultFahrenheit(): bool =
  ## For --tui when no unit was saved: °F where the locale's country uses it.
  for v in ["LC_ALL", "LC_MEASUREMENT", "LANG"]:
    let loc = getEnv(v)
    if loc.len > 0:
      return loc.startsWith("en_US") or loc.startsWith("en_LR") or loc.startsWith("my_MM")
  false

when defined(windows) and appType == "gui":
  # The release exe is a GUI program, which has no console: output from the
  # command-line flags would go nowhere. Attach to the terminal it was started
  # from, if any. --tui needs the console to itself, so it lives in
  # loadline-cli.exe (the same program built as a console app).
  proc AttachConsole(pid: int32): int32 {.stdcall, dynlib: "kernel32", importc.}
  proc useParentConsole() =
    if AttachConsole(-1) != 0:   # ATTACH_PARENT_PROCESS
      discard reopen(stdout, "CONOUT$", fmWrite)
      discard reopen(stderr, "CONOUT$", fmWrite)
else:
  proc useParentConsole() = discard

when isMainModule:
  var
    debug = false
    mode = ""
    serveAt = ""
    interval = 0
    admin = false
    settingsUid = -1
  for kind, key, val in getopt():
    case key
    of "dump", "tui", "api-types", "version", "v", "help", "h": mode = key
    of "serve":
      mode = "serve"
      serveAt = val
    of "interval":
      interval = (try: parseInt(val) except CatchableError: -1)
      if interval notin 100 .. 3_600_000:
        useParentConsole()
        stderr.writeLine "--interval wants milliseconds between 100 and 3600000"
        quit 1
    of "debug": debug = true
    of "admin": admin = true
    # The next two are for the copy that `startAsAdmin` starts.
    of "after": waitForExit(try: parseInt(val) except CatchableError: 0)
    of "user": settingsUid = (try: parseInt(val) except CatchableError: -1)
    else:
      useParentConsole()
      stderr.writeLine "unknown option: " & key & " (try --help)"
      quit 1
  if mode.len > 0: useParentConsole()
  useSettingsOf(settingsUid)
  if admin and mode.len == 0 and not isAdmin():
    let (outcome, message) = startAsAdmin()
    if outcome == elFailed:
      useParentConsole()
      stderr.writeLine "--admin: " & message
    quit(if outcome == elStarted: 0 else: 1)
  case mode
  of "": runApp(debug)
  of "dump": dump()
  of "api-types":
    when defined(nimony):
      stderr.writeLine "--api-types needs a build with Nim 2"
      quit 1
    else: stdout.write apiTypes
  of "version", "v": echo AppName, " ", AppVersion
  of "help", "h": stdout.write usage
  of "tui":
    when defined(windows) and appType == "gui":
      stderr.writeLine "On Windows, run the terminal dashboard with: loadline-cli --tui"
      quit 1
    else:
      let settings = loadSettings()
      let fahrenheit = if settings.tempUnit.isSome: settings.tempUnit.get == tuFahrenheit
                       else: defaultFahrenheit()
      runTui(AppName, AppVersion, if interval > 0: interval else: settings.interval, fahrenheit)
  of "serve":
    try:
      serve(serveAt, if interval > 0: interval else: 5000, AppVersion)
    except CatchableError as e:
      stderr.writeLine "--serve: " & errorText(e)
      quit 1
