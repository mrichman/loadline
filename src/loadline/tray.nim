## Menu bar extra (macOS), notification-area icon (Windows) or AppIndicator
## (Linux) with the chosen readings and a summary of the latest sample. While it is
## on, closing the window hides it and the app keeps running from the icon.

import webview, traytext, panel, native/commands

when defined(macosx): import native/tray_macos as native
elif defined(windows): import native/tray_windows as native
elif not gtk4: import native/tray_gtk as native
# AppIndicator menus are GTK 3.

const supported = declared(native.install)

when defined(macosx):
  {.compile: "native/panel_macos.m".}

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

var enabled: bool

proc trayAvailable*(): bool =
  ## False on Linux without an AppIndicator library.
  when supported: native.available() else: false

proc installTray*(view: Webview; appName, iconPng: string; onCommand: proc (cmd: MenuCommand)) =
  ## Hooks up the window; the icon appears once `setTrayEnabled(true)`.
  ## `iconPng` is for Linux, which needs a picture file.
  when supported: native.install(view.nativeWindow, appName, iconPng, onCommand)

proc setTrayEnabled*(on: bool) =
  ## Turning it off while the window is hidden shows the window again, so the
  ## app can't end up with no way back.
  if on != enabled:
    enabled = on
    when supported: native.setEnabled(on)

proc trayEnabled*(): bool = enabled

proc updateTray*(title, tooltip: string; cells: openArray[TrayCell]; lines: openArray[string];
                 paused: bool) =
  ## `cells` are what macOS draws in the menu bar; `title` is the same as plain
  ## text, for Linux panels and VoiceOver. `tooltip` is one line, for Windows.
  ## `lines` are the read-only summary at the top of the tray menu.
  if not enabled: return
  when supported: native.update(title, tooltip, cells, lines, paused)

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

proc removeTray*() =
  ## Before exit: Windows otherwise leaves a dead icon behind until the mouse
  ## passes over it.
  when supported: native.remove()
