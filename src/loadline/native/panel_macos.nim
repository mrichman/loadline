## The CPU, RAM, disk and network panels of the macOS menu bar item: one view
## that draws everything, in a borderless panel that doesn't activate the app
## (activating would bring the main window forward too). It closes on a click
## elsewhere, Esc, or a switch to another app or space.

when defined(nimony):
  # "v2" without its automatic closures: the methods of a class are cdecl.
  {.feature: "lenientnils", feature: "untyped", feature: "assumeSync", feature: "anonBlockBreaks",
    feature: "lenientAliasing", feature: "varToverloads", feature: "implicitGenerics",
    feature: "ignoreStyle", feature: "lenientconverters", feature: "staticOverloads",
    feature: "lenientFloats".}

import std/[math, options, strutils, tables]
when defined(nimony): import ../nimony_threads
else: import std/atomics
import cocoa, ../[panel, procactions], ../platform/objc

{.passL: "-framework CoreGraphics".}

const
  width = 300.0
  margin = 12.0
  inner = width - 2 * margin   # between the margins
  rowHeight = 22.0
  lineHeight = 16.0            # of further lines in a row
  cornerRadius = 12.0
  closed = -1

type
  Callback* = proc ()

  Look = object
    ## How a process is shown.
    name: string
    icon: ObjcId

var
  NSFontWeightMedium {.importc.}: float
  NSFontWeightSemibold {.importc.}: float
  NSFontWeightBold {.importc.}: float
  NSAccessibilityStaticTextRole {.importc.}: ObjcId
  NSWorkspaceApplicationKey {.importc.}: ObjcId
  NSWorkspaceDidActivateApplicationNotification {.importc.}: ObjcId
  NSWorkspaceActiveSpaceDidChangeNotification {.importc.}: ObjcId

  contents: array[PanelKind, Option[Panel]]   # none before the first sample
  shown: PanelKind                            # the one in the panel
  openKind: Atomic[int]                       # ord(shown) while open, or `closed`
  view, window: ObjcId
  anchor: NSRect                              # the reading it hangs from
  monitors: seq[ObjcId]
  clickElsewhere, clickInApp: ObjcId          # blocks
  onWindow, onSettings: Callback
  looks: Table[(int, string), Look]           # with the name, as PIDs get reused

openKind.store closed

{.push cdecl, importc.}
proc NSRectFill(r: NSRect)
proc NSRectFillUsingOperation(r: NSRect; operation: uint)
proc CGContextBeginTransparencyLayer(context, info: pointer)
proc CGContextEndTransparencyLayer(context: pointer)
{.pop.}

# ------------------------------------------------------------------ drawing

proc rect(x, y, w, h: float): NSRect = NSRect(x: x, y: y, w: w, h: h)
proc midX(r: NSRect): float = r.x + r.w / 2
proc midY(r: NSRect): float = r.y + r.h / 2
proc maxX(r: NSRect): float = r.x + r.w
proc maxY(r: NSRect): float = r.y + r.h

proc nsColor(c: PanelColor): ObjcId =
  case c
  of pcNone: color"labelColor"
  of pcRed: color"systemRedColor"
  of pcBlue: color"systemBlueColor"
  of pcGray: color"systemGrayColor"
  of pcTeal: color"systemTealColor"
  of pcIndigo: color"systemIndigoColor"
  of pcOrange: color"systemOrangeColor"
  of pcPink: color"systemPinkColor"
  of pcGreen: color"systemGreenColor"

proc alpha(color: ObjcId; a: float): ObjcId = color.get("colorWithAlphaComponent:", a)

proc fill(r: NSRect; color: ObjcId) =
  color.call("setFill")
  NSRectFillUsingOperation(r, sourceOver)

proc roundedPath(r: NSRect; radius: float): ObjcId =
  objcClass("NSBezierPath").get("bezierPathWithRoundedRect:xRadius:yRadius:", r, radius, radius)

proc fillRounded(r: NSRect; radius: float; color: ObjcId) =
  color.call("setFill")
  roundedPath(r, radius).call("fill")

template clipped(r: NSRect; radius: float; body: untyped) =
  objcClass("NSGraphicsContext").call("saveGraphicsState")
  roundedPath(r, radius).call("addClip")
  body
  objcClass("NSGraphicsContext").call("restoreGraphicsState")

proc draw(s: string; x, y, w: float; size: float; align = textLeft; weight = 0.0;
          color = color"labelColor") =
  ## Draws one line, truncated to `w`; `x` is the left, middle or right edge.
  const truncateTail = 4'u
  let style = objcClass("NSMutableParagraphStyle").get("new").get("autorelease")
  style.call("setLineBreakMode:", truncateTail)
  style.call("setAlignment:", align)
  let left = if align == textLeft: x elif align == textRight: x - w else: x - w / 2
  nsString(s).call("drawInRect:withAttributes:", rect(left, y, w, ceil(size * 1.4)), nsDictionary({
    NSFontAttributeName: digitFont(size, weight),
    NSForegroundColorAttributeName: color,
    NSParagraphStyleAttributeName: style}))

proc drawHeading(s: string; y: float) =
  ## A section title between two hairlines.
  let font = objcClass("NSFont").get("systemFontOfSize:", 11.5)
  let half = ceil(textSize(s, font).w) / 2 + 10
  let line = width / 2 - half - margin
  s.draw width / 2, y, width, 11.5, textCenter, color = color"secondaryLabelColor"
  fill rect(margin, y + 8, line, 1), color"separatorColor"
  fill rect(width / 2 + half, y + 8, line, 1), color"separatorColor"

proc drawImage(image: ObjcId; r: NSRect) =
  image.call("drawInRect:fromRect:operation:fraction:respectFlipped:hints:", r, NSRect(),
             sourceOver, 1.0, true, nilId)

proc drawSymbol(name: string; box: NSRect) =
  let image = symbolImage(name)
  if image.isNil: return
  let size = image.send(NSSize, "size")
  let scale = min(box.w / size.w, box.h / size.h)
  let r = rect(box.midX - size.w * scale / 2, box.midY - size.h * scale / 2,
               size.w * scale, size.h * scale)
  # Tinted in a layer of its own, or the color would go on everything below.
  let context = objcClass("NSGraphicsContext").get("currentContext").send(pointer, "CGContext")
  CGContextBeginTransparencyLayer(context, nil)
  image.drawImage r
  color"secondaryLabelColor".call("setFill")
  NSRectFillUsingOperation(rect(r.x - 1, r.y - 1, r.w + 2, r.h + 2), sourceIn)
  CGContextEndTransparencyLayer(context)

proc look(pid: int; name: string): Look =
  ## An app's own name and icon, or else the process name and the icon of its
  ## program file.
  let key = (pid, name)
  if key in looks: return looks.getOrDefault(key)
  let app = objcClass("NSRunningApplication").get("runningApplicationWithProcessIdentifier:", pid.cint)
  var icon = app.get("icon")
  if icon.isNil:
    let path = programPath(pid)
    icon = objcClass("NSWorkspace").get("sharedWorkspace").get("iconForFile:",
      nsString(if path.len > 0: path else: "/usr/bin/true"))   # the plain executable icon
  # MediaRemoteUIService's display name is one invisible formatting character,
  # which controlCharacterSet includes.
  let blank = objcClass("NSMutableCharacterSet").get("whitespaceAndNewlineCharacterSet")
  blank.call("formUnionWithCharacterSet:", objcClass("NSCharacterSet").get("controlCharacterSet"))
  let shownName = app.get("localizedName").get("stringByTrimmingCharactersInSet:", blank).text
  if looks.len > 100:
    for old in looks.values: old.icon.call("release")
    looks.clear
  result = Look(name: if shownName.len > 0: shownName else: name, icon: icon.get("retain"))
  looks[key] = result

proc drawRing(p: Panel; center: NSPoint) =
  proc arc(start, sweep: float; color: ObjcId) {.closure.} =
    let path = objcClass("NSBezierPath").get("bezierPath")
    path.call("appendBezierPathWithArcWithCenter:radius:startAngle:endAngle:", center, 47.0,
              start, start + sweep)
    path.call("setLineWidth:", 10.0)
    color.call("setStroke")
    path.call("stroke")

  arc 0, 360, color"systemGrayColor".alpha(0.45)
  # The view is flipped, so growing angles run clockwise from the top (-90°).
  var angle = -90.0
  for part in p.parts:
    let sweep = min(360.0, part.percent * 3.6)
    if sweep > 0.5: arc angle, sweep, nsColor(part.color)
    angle += sweep
  p.total.draw center.x, center.y - 11, 80, 17, textCenter, NSFontWeightSemibold

proc drawChart(values: seq[float]; r: NSRect; color: ObjcId; down = false) =
  ## Values in % of the height, newest at the right edge; `down` hangs the
  ## chart from the top of the rect.
  if values.len < 2: return
  let base = if down: r.y else: r.maxY
  let sign = if down: 1.0 else: -1.0
  let step = r.w / float(panelHistory - 1)
  let left = r.maxX - step * float(values.len - 1)
  let line = objcClass("NSBezierPath").get("bezierPath")
  for i, value in values:
    let height = 1 + (r.h - 1) * clamp(value, 0.0, 100.0) / 100
    let point = NSPoint(x: left + step * i.float, y: base + sign * height)
    if i == 0: line.call("moveToPoint:", point) else: line.call("lineToPoint:", point)
  let area = line.get("copy").get("autorelease")
  area.call("lineToPoint:", NSPoint(x: r.maxX, y: base))
  area.call("lineToPoint:", NSPoint(x: left, y: base))
  area.call("closePath")
  const roundJoin = 1'u
  line.call("setLineJoinStyle:", roundJoin)   # spikes would grow long miters
  color.alpha(0.55).call("setFill")
  area.call("fill")
  color.call("setStroke")
  line.call("stroke")

proc drawCores(cores: seq[PanelPart]; r: NSRect) =
  let gap = if cores.len > 32: 1.0 else: 2.0
  let w = (r.w - gap * float(cores.len - 1)) / cores.len.float
  for i, core in cores:
    let slot = rect(r.x + (w + gap) * i.float, r.y, w, r.h)
    clipped slot, min(3.0, w / 2):
      fill slot, color"systemGrayColor".alpha(0.18)
      let h = r.h * min(100.0, core.percent) / 100
      fillRounded rect(slot.x, slot.maxY - h, w, h), min(2.0, h / 2), nsColor(core.color)

proc drawBar(parts: seq[PanelPart]; r: NSRect) =
  clipped r, 3:
    fill r, color"systemGrayColor".alpha(0.45)
    var x = r.x
    for part in parts:
      let w = r.w * part.percent / 100
      nsColor(part.color).call("setFill")
      NSRectFill(rect(x, r.y, w, r.h))
      x += w

proc drawGrid(checks: seq[PanelPart]; r: NSRect) =
  const (columns, rows, gap) = (30, 3, 2.0)
  let w = (r.w - gap * float(columns - 1)) / columns.float
  let h = (r.h - gap * float(rows - 1)) / rows.float
  for i in 0 ..< min(checks.len, columns * rows):
    let c = checks[i].color
    fillRounded rect(r.x + (w + gap) * float(i mod columns), r.y + (h + gap) * float(i div columns), w, h),
                1.5, (if c == pcGray: nsColor(c).alpha(0.25) else: nsColor(c))

proc drawSpeeds(speeds: seq[PanelRow]; y: float) =
  ## Upload and download in large figures, each beside an arrow in a tile.
  for i, s in speeds:
    let color = nsColor(s.color)
    let tile = rect(margin + 5, y + 14 + 47 * i.float, 28, 28)
    fillRounded tile, 5, color.alpha(0.18)
    (if i == 0: "↑" else: "↓").draw tile.midX, tile.y + 3, 28, 17, textCenter, NSFontWeightSemibold, color
    let w = ceil(textSize(s.value, digitFont(20, NSFontWeightBold)).w) + 1
    s.value.draw 53, tile.y - 4, w, 20, textLeft, NSFontWeightBold, color
    s.symbol.draw 53 + w + 4, tile.y + 5, 50, 11.5, textLeft, NSFontWeightSemibold, color
    s.label.draw 53, tile.y + 19, 90, 11.5, color = color"secondaryLabelColor"

proc drawFacts(facts: seq[PanelRow]; middle: float) =
  var y = middle - 29 * facts.len.float / 2
  for f in facts:
    drawSymbol f.symbol, rect(154, y + 6, 14, 14)
    f.value.draw 178, y, width - 178 - 4, 12.5, textLeft, NSFontWeightSemibold
    f.label.draw 178, y + 15, 110, 9, color = color"secondaryLabelColor"
    y += 29

proc drawRow(row: PanelRow; y: float) =
  var x = margin
  if row.color != pcNone:
    fillRounded rect(x, y + 5, 10, 10), 3, nsColor(row.color)
    x += 18
  let w = ceil(textSize(row.label, digitFont(12.5)).w) + 1
  row.label.draw x, y + 1, w, 12.5
  let lines = row.value.split('\n')
  for i, line in lines:
    line.draw width - margin, y + 1 + lineHeight * i.float, inner + margin - x - w - 6, 12.5,
              textRight, NSFontWeightSemibold

proc drawLoads(loads: seq[PanelRow]; y: float) =
  let w = inner / loads.len.float
  for i, load in loads:
    let x = margin + w * (i.float + 0.5)
    load.label.draw x, y, w, 10, textCenter, color = color"secondaryLabelColor"
    load.value.draw x, y + 13, w, 16, textCenter, NSFontWeightSemibold

proc drawProcesses(procs: seq[PanelRow]; top: float) =
  const
    right = width - margin
    second = right - 68   # the download column, left of the upload one
  let two = procs[0].value2.len > 0
  proc title(s: string; x, w: float; align = textLeft) {.closure.} =
    s.draw x, top, w, 11.5, align, NSFontWeightMedium, color"secondaryLabelColor"
  title "Process", 34, 150
  if two:
    fillRounded rect(second - 11, top + 3, 11, 11), 3, nsColor(pcBlue)
    fillRounded rect(right - 11, top + 3, 11, 11), 3, nsColor(pcRed)
  else: title "Usage", right, 100, textRight

  var y = top + rowHeight
  for p in procs:
    var name = p.label
    if p.pid != 0:   # 0: a blank row
      let look = look(p.pid, p.label)
      name = look.name
      look.icon.drawImage rect(margin, y + 3, 14, 14)
    name.draw 34, y + 1, (if two: 118.0 else: 185.0), 12.5
    if two:
      p.value.draw second, y + 2, 66, 11, textRight, NSFontWeightSemibold
      p.value2.draw right, y + 2, 66, 11, textRight, NSFontWeightSemibold
    else:
      p.value.draw right, y + 1, 65, 12.5, textRight, NSFontWeightSemibold
    y += rowHeight

# ------------------------------------------------------------------ layout

proc layout(p: Panel; draw: bool): float =
  ## Lays everything out from the top and returns the height it takes; sections
  ## the machine has no data for are left out.
  var y = 12.0

  template drawing(body: untyped) =
    if draw: body

  proc heading(title: string) {.closure.} =
    if draw: drawHeading title, y

  proc rows(rows: seq[PanelRow]) {.closure.} =
    for row in rows:   # a value with line breaks makes its row taller
      if draw: drawRow row, y
      y += rowHeight + lineHeight * row.value.count('\n').float

  drawing: p.title.draw width / 2, y, 200, 14, textCenter, NSFontWeightSemibold
  y += 34

  drawing:
    if p.speeds.len > 0: drawSpeeds p.speeds, y
    else: p.drawRing NSPoint(x: 81, y: y + 60)
    drawFacts p.facts, y + 60
  y += 134

  heading "Usage history"
  y += 22
  if p.rates.up.len > 0:
    drawing:
      drawChart p.rates.up, rect(margin, y, inner, 44), nsColor(pcRed)
      drawChart p.rates.down, rect(margin, y + 44, inner, 44), nsColor(pcBlue), down = true
      p.rates.upPeak.draw margin + 2, y, 100, 9
      p.rates.downPeak.draw margin + 2, y + 76, 100, 9
    y += 96
  else:
    drawing: drawChart p.history, rect(margin, y, inner, 64), nsColor(pcBlue)
    y += 68
  if p.cores.len > 0:
    drawing: drawCores p.cores, rect(margin, y, inner, 46)
    y += 54

  if p.grid.len > 0:
    heading "Connectivity history"
    drawing: drawGrid p.grid, rect(margin, y + 22, inner, 28)
    y += 58

  heading "Details"
  y += 24
  if p.bar and p.details.len > 0:
    rows p.details[0 .. 0]
    y += 2
    drawing: drawBar p.parts, rect(margin, y, inner, 10)
    y += 14
    rows p.details[1 .. ^1]
  else: rows p.details
  y += 5

  for section in p.sections:
    heading section.title
    y += 24
    rows section.rows
    y += 5

  if p.loads.len > 0:
    heading "Average load"
    drawing: drawLoads p.loads, y + 23
    y += 66

  if p.procs.len > 0:
    heading "Top processes"
    drawing: drawProcesses p.procs, y + 24
    y += 46 + rowHeight * p.procs.len.float
  y + 8

proc description(p: Panel): string =
  ## VoiceOver gets the drawn text as one description.
  result = p.title & " " & p.total & ". "
  for r in p.speeds: result.add r.label & ": " & r.value & " " & r.symbol & ". "
  for r in p.facts: result.add r.label & ": " & r.value & ". "
  for r in p.details: result.add r.label & " " & r.value & ". "
  for s in p.sections:
    result.add s.title & ". "
    for r in s.rows: result.add r.label & " " & r.value & ". "
  for r in p.loads: result.add "Load, " & r.label & ": " & r.value & ". "
  for r in p.procs:
    if r.pid == 0: continue
    result.add look(r.pid, r.label).name & ": " & (
      if r.value2.len > 0: "download " & r.value & ", upload " & r.value2 else: r.value) & ". "

# ------------------------------------------------------------------ the window

proc isOpen(): bool = openKind.load != closed

proc openPanel*(): Option[PanelKind] =
  ## The kind of the open panel. Safe from any thread.
  let kind = openKind.load
  if kind != closed: some(PanelKind(kind)) else: none[PanelKind]()

proc workspaceNotifications(): ObjcId =
  objcClass("NSWorkspace").get("sharedWorkspace").get("notificationCenter")

proc close*() =
  if not isOpen(): return
  openKind.store closed
  window.call("orderOut:", nilId)
  for m in monitors:
    objcClass("NSEvent").call("removeMonitor:", m)
    m.call("release")
  monitors.setLen 0
  workspaceNotifications().call("removeObserver:", view)

proc newView(): ObjcId =
  let class = subclass("LLPanelView", "NSView"):
    proc flipped(self: ObjcId): bool {.selector: "isFlipped".} = true

    proc draw(self: ObjcId; dirty: NSRect) {.selector: "drawRect:".} =
      # The material alone lets a bright window behind it wash out the gray text.
      fill self.send(NSRect, "bounds"), color"windowBackgroundColor".alpha(0.85)
      if contents[shown].isSome: discard contents[shown].get.layout(draw = true)

    proc isElement(self: ObjcId): bool {.selector: "isAccessibilityElement".} = true
    proc role(self: ObjcId): ObjcId {.selector: "accessibilityRole".} = NSAccessibilityStaticTextRole
    proc value(self: ObjcId): ObjcId {.selector: "accessibilityValue".} =
      nsString(if contents[shown].isSome: contents[shown].get.description else: "")

    proc showWindow(self, sender: ObjcId) {.selector: "showWindow:".} =
      close()
      onWindow()
    proc showSettings(self, sender: ObjcId) {.selector: "showSettings:".} =
      close()
      onSettings()

    proc switched(self, notification: ObjcId) {.selector: "workspaceSwitched:".} =
      ## To another app or space.
      let app = notification.get("userInfo").get("objectForKey:", NSWorkspaceApplicationKey)
      let this = objcClass("NSRunningApplication").get("currentApplication")
      if not app.send(bool, "isEqual:", this): close()
  class.get("alloc").get("initWithFrame:", rect(0, 0, width, 100))

proc drawMask(self: pointer; bounds: NSRect): bool {.cdecl.} =
  fillRounded bounds, cornerRadius, color"blackColor"
  true

proc addButton(symbol, label: string; action: Sel; x: float) =
  let b = objcClass("NSButton").get("buttonWithTitle:target:action:", nsString"", view, action)
  let image = symbolImage(symbol, nsString(label))
  b.call("setImage:", image)
  if image.isNil: b.call("setTitle:", nsString(label))
  b.call("setImagePosition:", if image.isNil: 0'u else: 1'u)   # NSNoImage, NSImageOnly
  b.call("setBordered:", false)
  b.call("setContentTintColor:", color"secondaryLabelColor")
  b.call("setToolTip:", nsString(label))
  b.call("setAccessibilityLabel:", nsString(label))
  b.call("setFrame:", rect(x, 10, 24, 22))
  view.call("addSubview:", b)

proc newWindow(): ObjcId =
  const
    nonactivating = 1'u shl 7
    buffered = 2'u
    popUpMenuLevel = 101
    moveToActiveSpace = 1'u shl 1
    fullScreenAuxiliary = 1'u shl 8
    popoverMaterial = 6
    alwaysActive = 1
    stretch = when defined(arm64): 1 else: 0   # differs on Intel
    overlayScroller = 1
    neverElastic = 1

  let class = subclass("LLPanelWindow", "NSPanel"):
    proc canBecomeKey(self: ObjcId): bool {.selector: "canBecomeKeyWindow".} = true   # for Esc
    proc cancel(self, sender: ObjcId) {.selector: "cancelOperation:".} = close()
  result = class.get("alloc").get("initWithContentRect:styleMask:backing:defer:",
                                  rect(0, 0, width, 100), nonactivating, buffered, true)
  result.call("setLevel:", popUpMenuLevel)
  result.call("setOpaque:", false)
  result.call("setBackgroundColor:", color"clearColor")
  result.call("setHasShadow:", true)
  result.call("setHidesOnDeactivate:", false)
  result.call("setReleasedWhenClosed:", false)
  result.call("setExcludedFromWindowsMenu:", true)
  result.call("setCollectionBehavior:", moveToActiveSpace or fullScreenAuxiliary)

  let back = objcClass("NSVisualEffectView").get("new").get("autorelease")
  back.call("setMaterial:", popoverMaterial)
  back.call("setState:", alwaysActive)
  const r = cornerRadius
  let mask = objcClass("NSImage").get("imageWithSize:flipped:drawingHandler:",
                                      NSSize(w: 2 * r + 1, h: 2 * r + 1), false, newBlock(drawMask))
  mask.call("setCapInsets:", rect(r, r, r, r))   # an NSEdgeInsets, also four floats
  mask.call("setResizingMode:", stretch)
  back.call("setMaskImage:", mask)      # the material and the shadow
  back.call("setWantsLayer:", true)     # the views on top of it
  back.get("layer").call("setCornerRadius:", r)
  back.get("layer").call("setMasksToBounds:", true)
  result.call("setContentView:", back)

  # Scrolls only on screens too short for the whole panel.
  let scroll = objcClass("NSScrollView").get("alloc").get("initWithFrame:", back.send(NSRect, "bounds"))
    .get("autorelease")
  scroll.call("setAutoresizingMask:", resizeBoth)
  scroll.call("setDrawsBackground:", false)
  scroll.call("setHasVerticalScroller:", true)
  scroll.call("setAutohidesScrollers:", true)
  scroll.call("setScrollerStyle:", overlayScroller)
  scroll.call("setVerticalScrollElasticity:", neverElastic)
  scroll.call("setAutomaticallyAdjustsContentInsets:", false)
  scroll.call("setDocumentView:", view)
  back.call("addSubview:", scroll)
  addButton "chart.bar.fill", "Open Loadline", sel"showWindow:", 8
  addButton "gearshape", "Settings", sel"showSettings:", width - 32

proc place(p: Panel) =
  ## Fits the panel to its contents, hanging from the menu bar under the anchor.
  var screen = objcClass("NSScreen").get("mainScreen")
  for s in objcClass("NSScreen").get("screens"):
    let f = s.send(NSRect, "frame")
    if anchor.midX >= f.x and anchor.midX < f.maxX and anchor.midY >= f.y and anchor.midY < f.maxY:
      screen = s
  let visible = screen.send(NSRect, "visibleFrame")
  let full = p.layout(draw = false)
  let top = anchor.y - 4
  let h = min(full, top - visible.y - 8)
  let x = max(visible.x + 8, min(anchor.midX - width / 2, visible.maxX - width - 8))
  let frame = rect(round(x), round(top - h), width, h)
  if window.send(NSRect, "frame") != frame:
    window.call("setFrame:display:", frame, true)
    window.call("invalidateShadow")
  if view.send(NSRect, "frame").h != full:
    view.call("setFrameSize:", NSSize(w: width, h: full))

proc clickedElsewhere(self: pointer; event: ObjcId) {.cdecl.} =
  ## A click in another app. macOS 27 reports clicks on the status item here as
  ## well; closing now would make its button open the panel again.
  let p = objcClass("NSEvent").send(NSPoint, "mouseLocation")
  if p.x < anchor.x or p.x >= anchor.maxX or p.y <= anchor.y or p.y > anchor.maxY: close()

proc clickedInApp(self: pointer; event: ObjcId): ObjcId {.cdecl.} =
  ## A click in one of our windows. The status item's is left to its button,
  ## which toggles the panel or opens the menu.
  const statusLevel = 25
  let w = event.get("window")
  if w != window and w.send(int, "level") != statusLevel: close()
  event

proc watchForClosing() =
  const clicks = (1'u shl 1) or (1'u shl 3) or (1'u shl 25)   # left, right, other mouse down
  if clickElsewhere.isNil:
    clickElsewhere = newBlock(clickedElsewhere)
    clickInApp = newBlock(clickedInApp)
  let event = objcClass("NSEvent")
  for m in [event.get("addGlobalMonitorForEventsMatchingMask:handler:", clicks, clickElsewhere),
            event.get("addLocalMonitorForEventsMatchingMask:handler:", clicks, clickInApp)]:
    if not m.isNil: monitors.add m.get("retain")
  for name in [NSWorkspaceDidActivateApplicationNotification,
               NSWorkspaceActiveSpaceDidChangeNotification]:
    workspaceNotifications().call("addObserver:selector:name:object:", view,
                                  sel"workspaceSwitched:", name, nilId)

proc toggle*(kind: PanelKind; reading: NSRect; showWindow, showSettings: Callback) =
  ## Opens the panel under its reading (in screen coordinates), or closes it
  ## when open. The callbacks are for the buttons in the header.
  let same = isOpen() and shown == kind
  close()
  if same or contents[kind].isNone: return
  if view.isNil:
    view = newView()
    window = newWindow()
  onWindow = showWindow
  onSettings = showSettings
  anchor = reading
  shown = kind
  window.call("setTitle:", nsString(contents[kind].get.title))
  place contents[kind].get
  view.call("scrollPoint:", NSPoint())
  view.call("setNeedsDisplay:", true)
  window.call("makeKeyAndOrderFront:", nilId)
  openKind.store ord(kind)
  watchForClosing()

proc update*(kind: PanelKind; p: Panel) =
  ## Redraws the panel when it is open.
  contents[kind] = some p
  if isOpen() and shown == kind:
    autoreleasePool:
      place p
      view.call("setNeedsDisplay:", true)
