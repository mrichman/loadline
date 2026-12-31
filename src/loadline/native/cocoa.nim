## The parts of AppKit shared by the macOS menu bar, tray icon and panels.

when defined(nimony):
  {.feature: "v2".}

import ../platform/objc

{.passL: "-framework AppKit".}

const
  sourceOver* = 2'u           # NSCompositingOperation
  sourceIn* = 3'u
  resizeBoth* = 2'u or 16'u   # NSViewWidthSizable | NSViewHeightSizable

  # NSTextAlignment: the last two are the other way around on Intel.
  textLeft* = 0
  textCenter* = when defined(arm64): 1 else: 2
  textRight* = when defined(arm64): 2 else: 1

var
  NSFontAttributeName* {.importc.}: ObjcId
  NSForegroundColorAttributeName* {.importc.}: ObjcId
  NSParagraphStyleAttributeName* {.importc.}: ObjcId

proc app*(): ObjcId = objcClass("NSApplication").get("sharedApplication")

template color*(name: string): ObjcId = objcClass("NSColor").get(name)
  ## Such as `color"labelColor"`.

proc digitFont*(size: float; weight = 0.0): ObjcId =
  ## The system font with digits of equal width. Size 0 is the standard size.
  objcClass("NSFont").get("monospacedDigitSystemFontOfSize:weight:", size, weight)

proc textSize*(s: string; font: ObjcId): NSSize =
  nsString(s).send(NSSize, "sizeWithAttributes:", nsDictionary({NSFontAttributeName: font}))

proc symbolImage*(name: string; description = nilId): ObjcId =
  ## An SF Symbol; nil if this macOS doesn't have it.
  objcClass("NSImage").get("imageWithSystemSymbolName:accessibilityDescription:",
                           nsString(name), description)

proc addSeparator*(menu: ObjcId) =
  menu.call("addItem:", objcClass("NSMenuItem").get("separatorItem"))
