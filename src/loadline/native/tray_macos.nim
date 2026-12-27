## macOS menu bar extra: an NSStatusItem showing live readings, with a menu
## that summarizes the latest sample. A left click on a reading opens its panel
## (panel_macos.m) instead of the menu.
##
## While it is enabled, closing the window only hides it, and the app leaves
## the Dock (accessory activation policy) until the window is shown again,
## like other menu bar monitors. webview's window and app delegates are
## classes it registers at run time, so the two delegate methods this needs
## (windowShouldClose:, applicationShouldHandleReopen:hasVisibleWindows:) are
## added to those classes.

import std/math
import commands, ../[panel, traytext], ../platform/objc

{.passL: "-framework AppKit".}

const
  # Layout of the readings, in points.
  pad = 4.0
  gap = 10.0
  dot = 6.0
  dotGap = 5.0
  labelSize = 7.0
  valueSize = 12.0
  rateSize = 10.0

  # AppKit
  policyRegular = 0
  policyAccessory = 1
  leftMouseDown = 1'u
  rightMouseDown = 3'u
  controlKey = 1'u shl 18
  resizeBoth = 2'u or 16'u   # NSViewWidthSizable | NSViewHeightSizable
  variableLength = -1.0

  panelLabels: array[PanelKind, string] = ["CPU", "RAM", "SSD", ""]   # "": the network rates

type PanelCallback = proc () {.cdecl.}

proc ll_panel_toggle(kind: cint; anchor: NSRect; onWindow, onSettings: PanelCallback) {.importc, cdecl.}
proc ll_panel_close() {.importc, cdecl.}

var
  NSFontAttributeName {.importc.}: ObjcId
  NSForegroundColorAttributeName {.importc.}: ObjcId

  handler: CommandHandler
  window, target, menu, pauseItem, icon: ObjcId
  statusItem: ObjcId         # nil while the tray is off
  lineItems: seq[ObjcId]     # the summary at the top of the menu
  name, title: string
  enabled, paused: bool
  cells: seq[TrayCell]
  cellsView: ObjcId

proc app(): ObjcId = objcClass("NSApplication").get("sharedApplication")
proc color(name: static string): ObjcId = objcClass("NSColor").get(name)

proc showWindow() {.cdecl.} =
  app().call("setActivationPolicy:", policyRegular)
  window.call("makeKeyAndOrderFront:", nilId)
  app().call("activateIgnoringOtherApps:", true)

proc showSettings() {.cdecl.} =
  showWindow()   # the settings sheet is in the window
  handler(mcSettings)

# ------------------------------------------------------------------ readings

type Style = object
  font, attributes: ObjcId

proc style(size: float; color: ObjcId): Style =
  result.font = objcClass("NSFont").get("monospacedDigitSystemFontOfSize:weight:", size, 0.0)
  result.attributes = nsDictionary({NSFontAttributeName: result.font,
                                    NSForegroundColorAttributeName: color})

proc style(size: float): Style = style(size, color"labelColor")

proc width(s: string; style: Style): float =
  nsString(s).send(NSSize, "sizeWithAttributes:", style.attributes).w.ceil

proc draw(s: string; style: Style; x, baseline: float) =
  let y = baseline + style.font.send(float, "descender")
  nsString(s).call("drawAtPoint:withAttributes:", NSPoint(x: x, y: y), style.attributes)

proc width(cell: TrayCell): float =
  ## Columns are as wide as their usual widest text, so the item keeps its
  ## size from sample to sample.
  if cell.rates:
    let s = style(rateSize)
    dot + dotGap + max([width(cell.top, s), width(cell.bottom, s), width("9999 KB/s", s)])
  else:
    max(width(cell.top, style(labelSize)), width("100%", style(valueSize)))

iterator columns(): (TrayCell, float, float) =
  ## Each reading with its left edge and width.
  var x = pad
  for cell in cells:
    let w = cell.width
    yield (cell, x, w)
    x += w + gap

proc layoutWidth(): float =
  for _, x, w in columns(): result = x + w + pad

proc drawCells(bounds: NSRect) =
  let mid = bounds.y + bounds.h / 2
  for cell, x, w in columns():
    if cell.rates:
      let s = style(rateSize)
      let capHeight = s.font.send(float, "capHeight")
      for (text, baseline, fill) in [(cell.top, mid + 1.5, color"systemRedColor"),
                                     (cell.bottom, mid - 8.5, color"systemBlueColor")]:
        fill.call("setFill")
        let circle = NSRect(x: x, y: baseline + (capHeight - dot) / 2, w: dot, h: dot)
        objcClass("NSBezierPath").get("bezierPathWithOvalInRect:", circle).call("fill")
        draw(text, s, x + w - width(text, s), baseline)
    else:
      draw(cell.top, style(labelSize), x, mid + 3.5)
      draw(cell.bottom, style(valueSize), x, mid - 8.5)

proc newCellsView(): ObjcId =
  ## A subview of the status bar button, so labelColor follows the menu bar's
  ## own light or dark appearance.
  let class = subclass("LLCellsView", "NSView"):
    proc hitTest(self: ObjcId; point: NSPoint): ObjcId {.selector: "hitTest:".} =
      nilId   # clicks belong to the button

    proc draw(self: ObjcId; dirty: NSRect) {.selector: "drawRect:".} =
      drawCells(self.send(NSRect, "bounds"))
  class.get("alloc").get("initWithFrame:", NSRect())

proc applyCells() =
  ## Readings replace the icon; without any (all switched off, or no sample
  ## yet) the icon stays, so there is always something to click.
  let button = statusItem.get("button")
  if button.isNil: return
  let any = cells.len > 0
  if cellsView.get("superview") != button:
    cellsView.call("setAutoresizingMask:", resizeBoth)
    button.call("addSubview:", cellsView)
  cellsView.call("setHidden:", not any)
  button.call("setImage:", if any: nilId else: icon)
  button.call("setTitle:", nsString(if any or not icon.isNil: "" else: name))
  let length = if any: layoutWidth() else: variableLength
  if statusItem.send(float, "length") != length: statusItem.call("setLength:", length)
  cellsView.call("setFrame:", button.send(NSRect, "bounds"))
  button.call("setAccessibilityLabel:", nsString(if title.len > 0: name & ", " & title else: name))
  cellsView.call("setNeedsDisplay:", true)

# ------------------------------------------------------------------ clicks and menu

proc togglePanelUnderPointer(button: ObjcId): bool =
  ## Opens or closes the panel of the reading under the pointer. False when
  ## there is none there.
  # The click itself says the middle of the item wherever it was (seen on
  # macOS 27), so ask for the pointer's position.
  let pointer = objcClass("NSEvent").send(NSPoint, "mouseLocation")
  let height = cellsView.send(NSRect, "bounds").h
  for cell, x, w in columns():
    let kind = panelLabels.find(if cell.rates: "" else: cell.top)
    if kind < 0: continue
    # Half the gap on each side, so there are no dead spots between columns.
    let column = NSRect(x: x - gap / 2, w: w + gap, h: height)
    let anchor = button.get("window").send(NSRect, "convertRectToScreen:",
      cellsView.send(NSRect, "convertRect:toView:", column, nilId))
    if pointer.x >= anchor.x and pointer.x < anchor.x + anchor.w:
      ll_panel_toggle(kind.cint, anchor, showWindow, showSettings)
      return true

proc newTarget(): ObjcId =
  let class = subclass("LLTrayTarget", "NSObject"):
    proc command(self, item: ObjcId) {.selector: "command:".} =
      case (let c = toCommand(item.send(int, "tag")); c)
      of mcNone: discard
      of mcShow: showWindow()
      else: handler(c)

    proc clicked(self, button: ObjcId) {.selector: "statusClick:".} =
      ## Anything but a left click on a reading with a panel, VoiceOver's
      ## press included, opens the menu.
      let event = app().get("currentEvent")
      if not event.isNil and event.send(uint, "type") == leftMouseDown and
         (event.send(uint, "modifierFlags") and controlKey) == 0 and
         event.get("window") == button.get("window") and togglePanelUnderPointer(button):
        return
      ll_panel_close()
      statusItem.call("setMenu:", menu)   # with a menu set, the button opens it itself
      button.call("performClick:", nilId)
      statusItem.call("setMenu:", nilId)
  class.get("new")

proc add(menu: ObjcId; title: string; command: MenuCommand; key = ""): ObjcId {.discardable.} =
  result = menu.get("addItemWithTitle:action:keyEquivalent:", nsString(title), sel"command:",
                    nsString(key))
  result.call("setTarget:", target)
  result.call("setTag:", ord(command))

proc separator(menu: ObjcId) =
  menu.call("addItem:", objcClass("NSMenuItem").get("separatorItem"))

proc buildMenu() =
  menu = objcClass("NSMenu").get("alloc").get("initWithTitle:", nsString(name))
  menu.call("setAutoenablesItems:", false)
  menu.separator   # the summary goes above this
  menu.add "Show " & name, mcShow
  pauseItem = menu.add("Pause Updates", mcPause)
  menu.separator
  menu.add "Quit " & name, mcQuit, "q"

proc hookDelegates() =
  # NSWindow and NSApplication look at what their delegate responds to when it
  # is set, so each delegate is set again after its class gains a method.
  template hook(owner: ObjcId; methods: untyped) =
    let delegate = owner.get("delegate")
    if not delegate.isNil:
      addMethods(delegate.get("class"), methods)
      owner.call("setDelegate:", nilId)
      owner.call("setDelegate:", delegate)

  hook(window):
    proc shouldClose(self, sender: ObjcId): bool {.selector: "windowShouldClose:".} =
      if not enabled: return true
      sender.call("orderOut:", nilId)
      app().call("setActivationPolicy:", policyAccessory)

  hook(app()):
    proc shouldReopen(self, sender: ObjcId; visible: bool): bool {.
        selector: "applicationShouldHandleReopen:hasVisibleWindows:".} =
      if not visible: showWindow()
      true

# ------------------------------------------------------------------ interface

proc available*(): bool = true

proc install*(nativeWindow: pointer; appName, iconPng: string; onCommand: CommandHandler) =
  window = ObjcId(nativeWindow)
  name = appName
  handler = onCommand
  autoreleasePool:
    target = newTarget()
    cellsView = newCellsView()
    buildMenu()
    hookDelegates()

proc remove*() =
  if statusItem.isNil: return
  objcClass("NSStatusBar").get("systemStatusBar").call("removeStatusItem:", statusItem)
  statusItem.call("release")
  statusItem = nilId

proc setEnabled*(on: bool) =
  enabled = on
  autoreleasePool:
    if on and statusItem.isNil:
      statusItem = objcClass("NSStatusBar").get("systemStatusBar")
        .get("statusItemWithLength:", variableLength).get("retain")
      let button = statusItem.get("button")
      button.call("setTarget:", target)
      button.call("setAction:", sel"statusClick:")
      discard button.send(int, "sendActionOn:", (1'u shl leftMouseDown) or (1'u shl rightMouseDown))
      if icon.isNil:
        icon = objcClass("NSImage").get("imageWithSystemSymbolName:accessibilityDescription:",
                                        nsString"waveform.path.ecg", nsString(name)).get("retain")
        icon.call("setTemplate:", true)
      button.call("setToolTip:", nsString(name))
      applyCells()
    elif not on and not statusItem.isNil:
      ll_panel_close()
      cellsView.call("removeFromSuperview")
      remove()
      if not window.send(bool, "isVisible"): showWindow()

proc update*(newTitle, tooltip: string; newCells: openArray[TrayCell]; lines: openArray[string];
             isPaused: bool) =
  paused = isPaused
  title = newTitle
  cells = @newCells
  autoreleasePool:
    pauseItem.call("setTitle:", nsString(if paused: "Resume Updates" else: "Pause Updates"))
    applyCells()

    # Disabled items, which AppKit draws in the secondary label color. Updating
    # titles in place keeps an open menu live.
    while lineItems.len < lines.len:
      let item = objcClass("NSMenuItem").get("new").get("autorelease")
      item.call("setEnabled:", false)
      menu.call("insertItem:atIndex:", item, lineItems.len)
      lineItems.add item
    while lineItems.len > lines.len:
      menu.call("removeItem:", lineItems.pop)
    let look = style(0, color"secondaryLabelColor")   # 0: the standard size
    for i, line in lines:
      lineItems[i].call("setAttributedTitle:",
        objcClass("NSAttributedString").get("alloc").get("initWithString:attributes:",
          nsString(line), look.attributes).get("autorelease"))
