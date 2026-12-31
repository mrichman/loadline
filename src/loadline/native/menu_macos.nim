## macOS menu bar: the standard app / Edit / View / Window menus.
##
## WKWebView relies on the Edit menu for Cut/Copy/Paste/Select All (and
## Undo), so those items have no target and reach the web view through the
## responder chain. Check marks come from validateMenuItem:, which AppKit calls
## just before a menu opens.

when defined(nimony):
  # "v2" without its automatic closures: the methods of a class are cdecl.
  {.feature: "lenientnils", feature: "untyped", feature: "assumeSync", feature: "anonBlockBreaks",
    feature: "lenientAliasing", feature: "varToverloads", feature: "implicitGenerics",
    feature: "ignoreStyle", feature: "lenientconverters", feature: "staticOverloads",
    feature: "lenientFloats".}

import commands, cocoa, ../platform/objc, ../compat

const
  # NSEventModifierFlags
  shift = 1'u shl 17
  control = 1'u shl 18
  option = 1'u shl 19
  cmd = 1'u shl 20

var
  NSAboutPanelOptionApplicationIcon {.importc.}: ObjcId
  NSAboutPanelOptionApplicationName {.importc.}: ObjcId
  NSAboutPanelOptionApplicationVersion {.importc.}: ObjcId
  NSAboutPanelOptionVersion {.importc.}: ObjcId
  NSAboutPanelOptionCredits {.importc.}: ObjcId

  handler: CommandHandler
  aboutInfo: AboutInfo
  target: ObjcId
  theme = mcThemeSystem
  interval = mcInterval1000
  paused: bool

proc showAbout() =
  let style = objcClass("NSMutableParagraphStyle").get("new").get("autorelease")
  style.call("setAlignment:", textCenter)
  let credits = objcClass("NSAttributedString").get("alloc").get("initWithString:attributes:",
    nsString(aboutInfo.comments), nsDictionary({
      NSFontAttributeName: objcClass("NSFont").get("systemFontOfSize:", 11.0),
      NSForegroundColorAttributeName: objcClass("NSColor").get("secondaryLabelColor"),
      NSParagraphStyleAttributeName: style})).get("autorelease")
  # The icon is passed explicitly because, for a bare binary, the panel would
  # otherwise show the Finder icon of its folder.
  app().call("orderFrontStandardAboutPanelWithOptions:", nsDictionary({
    NSAboutPanelOptionApplicationIcon: app().get("applicationIconImage"),
    NSAboutPanelOptionApplicationName: nsString(aboutInfo.name),
    NSAboutPanelOptionApplicationVersion: nsString(aboutInfo.version),
    NSAboutPanelOptionVersion: nsString(""),
    NSAboutPanelOptionCredits: credits,
    nsString("Copyright"): nsString(aboutInfo.copyright & " · " & aboutInfo.license & " License")}))
  app().call("activateIgnoringOtherApps:", true)

proc newTarget(): ObjcId =
  ## The object our own menu items call.
  let class = subclass("LLMenuTarget", "NSObject"):
    proc command(self, item: ObjcId) {.selector: "command:".} =
      let c = toCommand(item.send(int, "tag"))
      case c
      of mcNone: discard
      of mcAbout: showAbout()
      else: handler(c)

    proc validate(self, item: ObjcId): bool {.selector: "validateMenuItem:".} =
      let c = toCommand(item.send(int, "tag"))
      if c == mcPause:
        item.call("setTitle:", nsString(if paused: "Resume Updates" else: "Pause Updates"))
      elif c in themeCommands: item.call("setState:", ord(c == theme))
      elif c in intervalCommands: item.call("setState:", ord(c == interval))
      true
  class.get("new")

proc newMenu(title = ""): ObjcId =
  objcClass("NSMenu").get("alloc").get("initWithTitle:", nsString(title)).get("autorelease")

proc item(menu: ObjcId; title: string; action: Sel; key = ""; modifiers = 0'u): ObjcId =
  result = menu.get("addItemWithTitle:action:keyEquivalent:", nsString(title), action, nsString(key))
  if modifiers != 0: result.call("setKeyEquivalentModifierMask:", modifiers)

proc add(menu: ObjcId; title: string; command: MenuCommand; key = "") =
  ## An item of ours.
  let item = menu.item(title, sel"command:", key)
  item.call("setTag:", ord(command))
  item.call("setTarget:", target)

proc add(menu: ObjcId; title, action: string; key = ""; modifiers = 0'u) =
  ## A standard item, handled by AppKit or the first responder.
  discard menu.item(title, sel(action), key, modifiers)

proc addMenu(menu: ObjcId; title: string): ObjcId =
  result = newMenu(title)
  menu.item(title, nil).call("setSubmenu:", result)

proc useIcon(png: string) =
  var png = png
  let data = objcClass("NSData").get("dataWithBytes:length:", png.toCString, png.len.uint)
  let icon = objcClass("NSImage").get("alloc").get("initWithData:", data).get("autorelease")
  if not icon.isNil: app().call("setApplicationIconImage:", icon)

proc install*(window, widget: pointer; about: AboutInfo; onCommand: CommandHandler) =
  handler = onCommand
  aboutInfo = about
  autoreleasePool:
    target = newTarget()
    # One window, no tabs: drops "Show Tab Bar" & co. from View and Window.
    objcClass("NSWindow").call("setAllowsAutomaticWindowTabbing:", false)
    # A bare binary (not an .app bundle) has no icon of its own: use the
    # embedded one for the Dock and the About panel.
    if about.iconPng.len > 0 and objcClass("NSBundle").get("mainBundle").get("bundleIdentifier").isNil:
      useIcon(about.iconPng)

    let bar = newMenu()

    let main = bar.addMenu(about.name)   # AppKit shows the app name in bold here
    main.add "About " & about.name, mcAbout
    main.addSeparator
    main.add "Settings…", mcSettings, ","
    if about.offerAdmin: main.add "Relaunch as Administrator…", mcAdmin
    main.addSeparator
    app().call("setServicesMenu:", main.addMenu("Services"))
    main.addSeparator
    main.add "Hide " & about.name, "hide:", "h"
    main.add "Hide Others", "hideOtherApplications:", "h", cmd or option
    main.add "Show All", "unhideAllApplications:"
    main.addSeparator
    main.add "Quit " & about.name, mcQuit, "q"

    let edit = bar.addMenu("Edit")
    edit.add "Undo", "undo:", "z"
    edit.add "Redo", "redo:", "z", cmd or shift
    edit.addSeparator
    edit.add "Cut", "cut:", "x"
    edit.add "Copy", "copy:", "c"
    edit.add "Paste", "paste:", "v"
    edit.add "Select All", "selectAll:", "a"
    edit.addSeparator
    edit.add "Find Process…", mcFind, "f"

    let view = bar.addMenu("View")
    view.add "Pause Updates", mcPause
    view.addSeparator
    let appearance = view.addMenu("Appearance")
    appearance.add "System", mcThemeSystem
    appearance.add "Light", mcThemeLight
    appearance.add "Dark", mcThemeDark
    let every = view.addMenu("Refresh Every")
    every.add "0.5 Seconds", mcInterval500
    every.add "1 Second", mcInterval1000
    every.add "2 Seconds", mcInterval2000
    every.add "5 Seconds", mcInterval5000
    view.addSeparator
    view.add "Enter Full Screen", "toggleFullScreen:", "f", cmd or control

    let windows = bar.addMenu("Window")
    windows.add "Minimize", "performMiniaturize:", "m"
    windows.add "Zoom", "performZoom:"
    windows.add "Close", "performClose:", "w"
    windows.addSeparator
    windows.add "Bring All to Front", "arrangeInFront:"
    app().call("setWindowsMenu:", windows)

    app().call("setMainMenu:", bar)

proc update*(newTheme, newInterval: MenuCommand; isPaused: bool) =
  theme = newTheme
  interval = newInterval
  paused = isPaused
