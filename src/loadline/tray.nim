## Menu bar extra (macOS), notification-area icon (Windows) or AppIndicator
## (Linux) with the chosen readings and a summary of the latest sample. While it is
## on, closing the window hides it and the app keeps running from the icon.
## See native/tray.h.

import webview, menu, traytext, panel

when defined(macosx):
  {.compile: "native/tray_macos.m".}
  {.compile: "native/panel_macos.m".}
elif defined(windows):
  {.compile: "native/tray_windows.c".}
  {.passL: "-lshell32".}
else:
  {.compile: "native/tray_gtk.c".}
  {.passL: "-ldl".}   # dlopen, for glibc before 2.34

type NmTrayCb = proc (cmd: cint) {.cdecl.}

proc ll_tray_available(): cint {.importc, cdecl.}
proc ll_tray_install(window: pointer; appName: cstring; iconPng: ptr char; iconLen: clong;
                     cb: NmTrayCb) {.importc, cdecl.}
proc ll_tray_set_enabled(on: cint) {.importc, cdecl.}
proc ll_tray_update(title, tooltip: cstring; lines: cstringArray; nlines, paused: cint)
  {.importc, cdecl.}
proc ll_tray_remove() {.importc, cdecl.}

when defined(macosx):
  type CTrayCell {.bycopy.} = object   # ll_tray_cell in tray.h
    top, bottom: cstring
    rates: cint
  proc ll_tray_set_cells(cells: ptr CTrayCell; ncells: cint) {.importc, cdecl.}

  # Same layouts as in native/panel.h.
  type
    CPanelRow {.bycopy.} = object
      label, value, value2, symbol: cstring
      color, pid: cint
    CPanelPart {.bycopy.} = object
      percent: cdouble
      color: cint
    CPanelData {.bycopy.} = object
      title, total: cstring
      history, up, down: ptr cdouble
      upPeak, downPeak: cstring
      parts, cores, grid: ptr CPanelPart
      speeds, facts, details, sections, loads, procs: ptr CPanelRow
      nhistory, nup, ndown, maxHistory, nparts, ncores, ngrid, nspeeds, nfacts, ndetails, nsections, nloads, nprocs: cint
      bar: cint
  proc ll_panel_open_kind(): cint {.importc, cdecl.}
  proc ll_panel_update(kind: cint; p: ptr CPanelData) {.importc, cdecl.}

var
  handler: proc (cmd: MenuCommand)
  enabled: bool

proc onTray(cmd: cint) {.cdecl.} =
  if handler != nil and cmd in ord(mcSettings) .. ord(mcFind):
    handler(MenuCommand(cmd))

proc trayAvailable*(): bool =
  ## False on Linux without an AppIndicator library.
  ll_tray_available() != 0

proc installTray*(view: Webview; appName, iconPng: string; onCommand: proc (cmd: MenuCommand)) =
  ## Hooks up the window; the icon appears once `setTrayEnabled(true)`.
  handler = onCommand
  ll_tray_install(view.nativeWindow, appName.cstring,
                  (if iconPng.len > 0: unsafeAddr iconPng[0] else: nil), iconPng.len.clong, onTray)

proc setTrayEnabled*(on: bool) =
  if on != enabled:
    enabled = on
    ll_tray_set_enabled(on.cint)

proc trayEnabled*(): bool = enabled

proc updateTray*(title, tooltip: string; cells: openArray[TrayCell]; lines: openArray[string];
                 paused: bool) =
  ## `cells` are what macOS draws in the menu bar; `title` is the same as plain
  ## text, for Linux panels and VoiceOver.
  if not enabled: return
  when defined(macosx):
    var c: seq[CTrayCell]
    for x in cells:
      c.add CTrayCell(top: x.top.cstring, bottom: x.bottom.cstring, rates: x.rates.cint)
    ll_tray_set_cells((if c.len > 0: addr c[0] else: nil), c.len.cint)
  let arr = allocCStringArray(lines)
  defer: deallocCStringArray(arr)
  ll_tray_update(title.cstring, tooltip.cstring, arr, lines.len.cint, paused.cint)

proc updatePanel*(kind: PanelKind; p: Panel) =
  ## What a click on a reading shows (macOS only).
  when defined(macosx):
    if not enabled: return
    proc rows(xs: seq[PanelRow]): seq[CPanelRow] =
      for x in xs:   # the strings belong to `p`, which outlives the call
        result.add CPanelRow(label: x.label.cstring, value: x.value.cstring,
                             value2: x.value2.cstring, symbol: x.symbol.cstring, color: x.color.cint, pid: x.pid.cint)
    proc parts(xs: seq[PanelPart]): seq[CPanelPart] =
      for x in xs: result.add CPanelPart(percent: x.percent, color: x.color.cint)
    template first(xs: untyped): untyped = (if xs.len > 0: unsafeAddr xs[0] else: nil)
    var flat: seq[PanelRow]   # C gets each title as a row of its own
    for s in p.sections:
      flat.add PanelRow(label: s.title, symbol: "heading")
      flat.add s.rows
    let
      (ring, cores, grid) = (parts(p.parts), parts(p.cores), parts(p.grid))
      (facts, details, sections) = (rows(p.facts), rows(p.details), rows(flat))
      speeds = rows(p.speeds)
      (loads, procs) = (rows(p.loads), rows(p.procs))
    var c = CPanelData(title: p.title.cstring, total: p.total.cstring,
                       history: first(p.history), up: first(p.rates.up),
                       down: first(p.rates.down), upPeak: p.rates.upPeak.cstring,
                       downPeak: p.rates.downPeak.cstring, parts: first(ring), cores: first(cores),
                       grid: first(grid), speeds: first(speeds),
                       facts: first(facts), details: first(details), sections: first(sections),
                       loads: first(loads), procs: first(procs),
                       nhistory: p.history.len.cint, nup: p.rates.up.len.cint,
                       ndown: p.rates.down.len.cint, maxHistory: panelHistory,
                       nparts: ring.len.cint, ncores: cores.len.cint,
                       ngrid: grid.len.cint, nspeeds: speeds.len.cint, nfacts: facts.len.cint,
                       ndetails: details.len.cint, nsections: sections.len.cint, nloads: loads.len.cint,
                       nprocs: procs.len.cint, bar: p.bar.cint)
    ll_panel_update(kind.cint, addr c)

proc netPanelOpen*(): bool {.nimcall, gcsafe.} =
  ## Safe from any thread.
  when defined(macosx): ll_panel_open_kind() == ord(pkNet) else: false

proc removeTray*() = ll_tray_remove()
