## Linux menu bar (GTK 3): File / View / Help, packed above the web view.
##
## webview puts its WebKitWebView straight into the window, so the view is
## moved into a vertical box under a GtkMenuBar. Window accelerators run
## before the focused widget sees a key, so Ctrl+Q / Ctrl+, also work while
## the page has focus.

import commands, gtk

var
  handler: CommandHandler
  aboutInfo: AboutInfo
  mainWindow: Widget
  logo, shortcuts: GObject
  items: array[MenuCommand, Widget]
  syncing: bool   # set while `update` changes check marks

proc showAbout() =
  let a = aboutInfo
  template show(logoProperty: string; logo: pointer) =
    gtk_show_about_dialog(mainWindow, "program-name", a.name.cstring, "version", a.version.cstring,
                          "comments", a.comments.cstring, "copyright", a.copyright.cstring,
                          "license-type", licenseMit, logoProperty.cstring, logo, nil)
  if logo.isNil: show "logo-icon-name", "utilities-system-monitor".cstring
  else: show "logo", logo

proc activated(item: Widget; data: pointer) {.cdecl.} =
  if syncing: return
  case (let c = toCommand(cast[int](data)); c)
  of mcNone: discard
  of mcAbout: showAbout()
  of mcThemeSystem .. mcInterval5000:
    # Radio items also fire for the item being switched off.
    if gtk_check_menu_item_get_active(item) != 0: handler(c)
  else: handler(c)

proc add(menu, item: Widget; command: MenuCommand; key = '\0') =
  ## `key` is pressed with Ctrl.
  gtk_menu_shell_append(menu, item)
  item.onActivate(activated, ord(command))
  items[command] = item
  if key != '\0':   # a GDK key code is the character itself for Latin-1
    gtk_widget_add_accelerator(item, "activate", shortcuts, key.cuint, controlMask, accelVisible)

proc add(menu: Widget; label: string; command: MenuCommand; key = '\0') =
  menu.add gtk_menu_item_new_with_mnemonic(label.cstring), command, key

proc addMenu(menu: Widget; label: string): Widget =
  result = gtk_menu_new()
  let holder = gtk_menu_item_new_with_mnemonic(label.cstring)
  gtk_menu_item_set_submenu(holder, result)
  gtk_menu_shell_append(menu, holder)

proc addRadios(menu: Widget; first: MenuCommand; labels: openArray[string]) =
  var group: pointer
  for i, label in labels:
    let item = gtk_radio_menu_item_new_with_mnemonic(group, label.cstring)
    group = gtk_radio_menu_item_get_group(item)
    menu.add item, MenuCommand(ord(first) + i)

proc useIcon(png: string) =
  let loader = gdk_pixbuf_loader_new()
  if gdk_pixbuf_loader_write(loader, png.cstring, png.len.csize_t, nil) != 0 and
     gdk_pixbuf_loader_close(loader, nil) != 0:
    let full = gdk_pixbuf_loader_get_pixbuf(loader)
    gtk_window_set_icon(mainWindow, full)   # taskbar / alt-tab
    logo = gdk_pixbuf_scale_simple(full, 128, 128, bilinear)
  g_object_unref(loader)

proc install*(window, widget: pointer; about: AboutInfo; onCommand: CommandHandler) =
  handler = onCommand
  aboutInfo = about
  mainWindow = window
  if about.iconPng.len > 0: useIcon(about.iconPng)
  shortcuts = gtk_accel_group_new()
  gtk_window_add_accel_group(mainWindow, shortcuts)
  let bar = gtk_menu_bar_new()

  let file = bar.addMenu("_File")
  file.add "_Preferences…", mcSettings, ','
  if about.offerAdmin: file.add "_Relaunch as Administrator…", mcAdmin
  file.separator
  file.add "_Quit", mcQuit, 'q'

  let view = bar.addMenu("_View")
  view.add gtk_check_menu_item_new_with_mnemonic("_Pause Updates"), mcPause
  view.separator
  view.addMenu("_Appearance").addRadios mcThemeSystem, ["_System", "_Light", "_Dark"]
  view.addMenu("_Refresh Every").addRadios mcInterval500,
    ["0.5 seconds", "_1 second", "_2 seconds", "_5 seconds"]
  view.separator
  view.add "_Find Process…", mcFind, 'f'

  bar.addMenu("_Help").add "_About " & about.name, mcAbout

  # window > webview  becomes  window > box > (menu bar, webview)
  let box = gtk_box_new(vertical, 0)
  g_object_ref(widget)
  gtk_container_remove(mainWindow, widget)
  gtk_box_pack_start(box, bar, 0, 0, 0)
  gtk_box_pack_start(box, widget, 1, 1, 0)
  g_object_unref(widget)
  gtk_container_add(mainWindow, box)
  gtk_widget_show_all(box)

proc update*(theme, interval: MenuCommand; paused: bool) =
  if mainWindow.isNil: return
  syncing = true
  gtk_check_menu_item_set_active(items[theme], 1)
  gtk_check_menu_item_set_active(items[interval], 1)
  gtk_check_menu_item_set_active(items[mcPause], paused.cint)
  syncing = false
