## The native menu bar, tray icon and panels, driven the way the OS drives them. A
## real (hidden) window is made where the test can have one: always on macOS
## and Windows, on Linux only with a display.

import std/unittest
import ../src/loadline/[traytext, native/commands]

var received: seq[MenuCommand]
proc record(cmd: MenuCommand) = received.add cmd

const
  about = AboutInfo(name: "Loadline", version: "1.0", comments: "Test", copyright: "© Test",
                    license: "MIT")
  cells = [TrayCell(top: "CPU", bottom: "13%"),
           TrayCell(top: "1.2 KB/s", bottom: "3 MB/s", rates: true)]
  ours = {mcSettings .. mcFind}

suite "commands":
  test "IDs from the OS that aren't ours are ignored":
    check toCommand(-1) == mcNone
    check toCommand(ord(MenuCommand.high) + 1) == mcNone
    check toCommand(ord(mcPause)) == mcPause

  test "every theme and refresh interval has its item":
    check themeCommand("system") == mcThemeSystem
    check themeCommand("light") == mcThemeLight
    check themeCommand("dark") == mcThemeDark
    for (ms, command) in {500: mcInterval500, 1000: mcInterval1000, 2000: mcInterval2000,
                          5000: mcInterval5000}:
      check intervalCommand(ms) == command

when defined(macosx):
  import std/[options, strutils]
  import ../src/loadline/[panel, platform/objc]
  import ../src/loadline/native/[cocoa, panel_macos]
  import ../src/loadline/native/menu_macos as menubar

  suite "Objective-C runtime":
    test "arguments and results of every size":
      autoreleasePool:
        let class = subclass("LLTestShapes", "NSObject"):
          proc grow(self: ObjcId; r: NSRect; by: float): NSRect {.selector: "grow:by:".} =
            NSRect(x: r.x - by, y: r.y - by, w: r.w + 2 * by, h: r.h + 2 * by)
          proc size(self: ObjcId; r: NSRect): NSSize {.selector: "size:".} = NSSize(w: r.w, h: r.h)
          proc both(self: ObjcId; a, b: bool): bool {.selector: "both:and:".} = a and b
        let shapes = class.get("new")
        let r = NSRect(x: 1, y: 2, w: 3, h: 4)
        check shapes.send(NSRect, "grow:by:", r, 1.0) == NSRect(x: 0, y: 1, w: 5, h: 6)
        check shapes.send(NSSize, "size:", r) == NSSize(w: 3, h: 4)
        check shapes.send(bool, "both:and:", true, true)
        check not shapes.send(bool, "both:and:", true, false)

    test "a wrong number of arguments doesn't compile":
      check not compiles(nilId.call("setTag:"))
      check not compiles(nilId.call("release", 1))

    test "text that isn't UTF-8 becomes an empty string":
      autoreleasePool: check nsString("\xFF").send(uint, "length") == 0

  suite "macOS menu bar":
    menubar.install(nil, nil, about, record)

    iterator items(menu: ObjcId): ObjcId =
      for i in 0 ..< menu.send(int, "numberOfItems"): yield menu.get("itemAtIndex:", i)

    proc allItems(menu: ObjcId): seq[ObjcId] =
      for item in menu.items:
        result.add item
        let submenu = item.get("submenu")
        if not submenu.isNil: result.add allItems(submenu)

    proc ownItems(): seq[(MenuCommand, ObjcId)] =
      for item in allItems(app().get("mainMenu")):
        if item.send(Sel, "action") == sel"command:":
          result.add (toCommand(item.send(int, "tag")), item)

    test "every command has an item that sends it":
      received.setLen 0
      var found: set[MenuCommand]
      for (command, item) in ownItems():
        found.incl command
        if command != mcAbout: item.get("target").call("command:", item)
      check found == ours + {mcAbout}
      check received.len == ours.card
      for command in received: check command in ours

    test "check marks follow the settings":
      menubar.update(mcThemeDark, mcInterval5000, true)
      for (command, item) in ownItems():
        check item.get("target").send(bool, "validateMenuItem:", item)
        check (item.send(int, "state") == 1) == (command in {mcThemeDark, mcInterval5000})
        if command == mcPause: check $item.get("title").send(cstring, "UTF8String") == "Resume Updates"

  suite "macOS menu bar panels":
    let anchor = NSRect(x: 400, y: 600, w: 50, h: 22)
    var pressed: string
    proc toggle(kind: PanelKind) =
      panel_macos.toggle(kind, anchor, proc () = (pressed.add "window "),
                         proc () = (pressed.add "settings "))
    proc panelView(): ObjcId =
      for w in app().get("windows"):
        if w.get("className").text == "LLPanelWindow":
          return w.get("contentView").get("subviews").get("firstObject").get("documentView")

    test "a panel opens once it has something to show, and closes on a second click":
      toggle pkCpu
      check openPanel().isNone
      for kind in PanelKind: panel_macos.update(kind, Panel(title: $kind, total: "1%"))
      toggle pkCpu
      check openPanel() == some pkCpu
      toggle pkNet   # another reading: switches
      check openPanel() == some pkNet
      toggle pkNet
      check openPanel().isNone

    test "every part draws, and is there for VoiceOver":
      let row = PanelRow(label: "Label", value: "1\n2", value2: "3", symbol: "clock", color: pcRed)
      let parts = @[PanelPart(percent: 40, color: pcBlue), PanelPart(percent: 0, color: pcGray)]
      var p = Panel(title: "All", total: "40%", parts: parts, cores: parts, grid: parts, bar: true,
                    history: @[1.0, 200.0, -5.0], facts: @[row], details: @[row, row], loads: @[row],
                    sections: @[PanelSection(title: "Section", rows: @[row])], procs: @[row])
      toggle pkRam
      let view = panelView()
      proc draws(): bool =
        panel_macos.update(pkRam, p)
        let bounds = view.send(NSRect, "bounds")
        let image = view.get("bitmapImageRepForCachingDisplayInRect:", bounds)
        view.call("cacheDisplayInRect:toBitmapImageRep:", bounds, image)
        bounds.h > 300 and not image.isNil
      autoreleasePool:
        check draws()
        p.rates = PanelRates(up: @[1.0, 2.0], down: @[3.0, 4.0], upPeak: "a", downPeak: "b")
        p.speeds = @[row, row]
        check draws()
        let spoken = view.get("accessibilityValue").text
        for part in ["All 40%", "Section", "Load, Label"]: check part in spoken

    test "the header's buttons close it":
      let view = panelView()
      view.call("showWindow:", nilId)
      check openPanel().isNone
      toggle pkRam
      view.call("showSettings:", nilId)
      check openPanel().isNone
      check pressed == "window settings "

elif defined(windows):
  import std/widestrs
  import ../src/loadline/native/[win32, menu_windows, tray_windows]

  {.push stdcall, importc, dynlib: "user32.dll".}
  proc CreateWindowExW(exStyle: uint32; class, title: WideCString; style: uint32;
                       x, y, w, h: int32; parent, menu, module: Handle; arg: pointer): Handle
  proc SendMessageW(window: Handle; message: uint32; wParam: uint; lParam: int): int
  proc GetMenu(window: Handle): Handle
  proc GetMenuState(menu: Handle; id, flags: uint32): uint32
  proc GetMenuStringW(menu: Handle; id: uint32; text: ptr Utf16Char; size: int32; flags: uint32): int32
  proc IsWindow(window: Handle): int32
  {.pop.}

  proc text(menu: Handle; command: MenuCommand): string =
    var buffer: array[128, Utf16Char]
    discard GetMenuStringW(menu, command.uint32, addr buffer[0], buffer.len.int32, 0)
    $cast[WideCString](addr buffer[0])

  suite "Windows menu bar and tray":
    let window = CreateWindowExW(0, newWideCString("STATIC"), newWideCString("test"),
                                 0x00CF0000'u32, 0, 0, 300, 200, nil, nil, nil, nil)
    require not window.isNil
    menu_windows.install(window, nil, about, record)
    tray_windows.install(window, "Loadline", "", record)

    test "every command reaches the handler":
      received.setLen 0
      for command in ours: check SendMessageW(window, WM_COMMAND, command.uint, 0) == 0
      check received.len == ours.card

    test "labels, with characters outside ASCII":
      let bar = GetMenu(window)
      for command in ours + {mcAbout}: check bar.text(command).len > 0
      check bar.text(mcSettings) == "&Settings…\tCtrl+,"
      check bar.text(mcAbout) == "&About Loadline"

    test "check marks follow the settings":
      menu_windows.update(mcThemeDark, mcInterval5000, true)
      for command in ours:
        let state = GetMenuState(GetMenu(window), command.uint32, 0)
        check ((state and MF_CHECKED) != 0) == (command in {mcThemeDark, mcInterval5000, mcPause})

    test "tray tips are cut to what fits":
      var tip: array[8, Utf16Char]
      tip.store "CPU…"
      check $cast[WideCString](addr tip[0]) == "CPU…"
      tip.store "0123456789"
      check $cast[WideCString](addr tip[0]) == "0123456"

    test "closing hides the window while the tray is on":
      # Whether the icon itself appears depends on a taskbar being there.
      ShowWindow(window, SW_SHOW)
      tray_windows.setEnabled(true)
      tray_windows.update("CPU 13%", "CPU 13%", cells, ["CPU 13%"], false)
      discard SendMessageW(window, WM_CLOSE, 0, 0)
      check IsWindow(window) != 0
      check IsWindowVisible(window) == 0

      tray_windows.setEnabled(false)
      check IsWindowVisible(window) != 0
      discard SendMessageW(window, WM_CLOSE, 0, 0)
      check IsWindow(window) == 0

else:
  import ../src/loadline/native/[gtk, menu_gtk, tray_gtk]
  {.passL: gorge("pkg-config --libs gtk+-3.0").}

  type GList = object
    data: Widget
    next, prev: ptr GList

  {.push cdecl, importc.}
  proc gtk_init_check(argc, argv: pointer): cint
  proc gtk_window_new(kind: cint): Widget
  proc gtk_label_new(text: cstring): Widget
  proc gtk_menu_item_activate(item: Widget)
  proc gtk_menu_item_get_label(item: Widget): cstring
  proc gtk_menu_item_get_submenu(item: Widget): Widget
  proc gtk_container_get_children(container: Widget): ptr GList
  proc g_signal_emit_by_name(obj: GObject; signal: cstring) {.varargs.}
  {.pop.}

  proc children(w: Widget): seq[Widget] =
    var node = gtk_container_get_children(w)
    while node != nil:
      result.add node.data
      node = node.next

  proc leaves(menu: Widget): seq[Widget] =
    ## The items that do something, in order.
    for item in menu.children:
      let submenu = gtk_menu_item_get_submenu(item)
      if not submenu.isNil: result.add submenu.leaves
      elif ($gtk_menu_item_get_label(item)).len > 0: result.add item   # not a separator

  suite "GTK menu bar and tray":
    if gtk_init_check(nil, nil) == 0:
      test "menu bar and tray (no display)": skip()
    else:
      let window = gtk_window_new(0)
      let page = gtk_label_new("the web view")
      gtk_container_add(window, page)
      menu_gtk.install(window, page, about, record)
      let box = window.children[0]
      let items = box.children[0].leaves

      test "the menu bar sits above the page":
        check box.children.len == 2
        check box.children[1] == page

      test "every command reaches the handler once":
        received.setLen 0
        check $gtk_menu_item_get_label(items[^1]) == "_About Loadline"
        for item in items[0 ..< ^1]: gtk_menu_item_activate(item)
        check received == @[mcSettings, mcQuit, mcPause, mcThemeSystem, mcThemeLight, mcThemeDark,
                            mcInterval500, mcInterval1000, mcInterval2000, mcInterval5000, mcFind]

      test "check marks follow the settings, without sending commands":
        received.setLen 0
        menu_gtk.update(mcThemeLight, mcInterval2000, true)
        check received.len == 0
        for i, on in [true, false, true, false, false, false, true, false]:   # Pause to 5 seconds
          check (gtk_check_menu_item_get_active(items[i + 2]) != 0) == on

      test "closing hides the window only while the tray is on":
        tray_gtk.install(window, "Loadline", "", record)
        proc stopped(): bool =
          var answer: cint
          g_signal_emit_by_name(window, "delete-event", nil, addr answer)
          answer != 0
        check not stopped()
        tray_gtk.setEnabled(true)
        tray_gtk.update("CPU 13%", "", cells, ["CPU 13%", "RAM 71%"], true)
        tray_gtk.update("CPU 14%", "", cells, ["CPU 14%"], false)
        check stopped() == tray_gtk.available()
        tray_gtk.setEnabled(false)
        check gtk_widget_get_visible(window) != 0 or not tray_gtk.available()
