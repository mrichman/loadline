## The parts of GTK 3 that the menu bar and the tray icon use. Linked with the
## flags webview.nim gets from pkg-config.

type
  Widget* = pointer        ## any GtkWidget
  GObject* = pointer
  ActivateCallback* = proc (item: Widget; data: pointer) {.cdecl.}

const
  controlMask* = 4.cint          # GDK_CONTROL_MASK
  accelVisible* = 1.cint         # GTK_ACCEL_VISIBLE
  vertical* = 1.cint             # GTK_ORIENTATION_VERTICAL
  licenseMit* = 7.cint           # GTK_LICENSE_MIT_X11
  bilinear* = 2.cint             # GDK_INTERP_BILINEAR

{.push cdecl, importc.}
proc g_signal_connect_data(obj: GObject; signal: cstring; callback, data, destroy: pointer;
                           flags: cint): culong
proc g_object_ref*(obj: GObject): GObject {.discardable.}
proc g_object_unref*(obj: GObject)

proc gtk_widget_show*(w: Widget)
proc gtk_widget_show_all*(w: Widget)
proc gtk_widget_hide*(w: Widget)
proc gtk_widget_destroy*(w: Widget)
proc gtk_widget_get_visible*(w: Widget): cint
proc gtk_widget_set_visible*(w: Widget; visible: cint)
proc gtk_widget_set_sensitive*(w: Widget; sensitive: cint)
proc gtk_widget_add_accelerator*(w: Widget; signal: cstring; group: GObject; key: cuint;
                                 modifiers, flags: cint)
proc gtk_container_add*(container, w: Widget)
proc gtk_container_remove*(container, w: Widget)
proc gtk_box_new*(orientation, spacing: cint): Widget
proc gtk_box_pack_start*(box, w: Widget; expand, fill: cint; padding: cuint)

proc gtk_window_present*(w: Widget)
proc gtk_window_set_icon*(w: Widget; icon: GObject)
proc gtk_window_add_accel_group*(w: Widget; group: GObject)
proc gtk_accel_group_new*(): GObject
proc gtk_show_about_dialog*(parent: Widget; firstProperty: cstring) {.varargs.}

proc gtk_menu_bar_new*(): Widget
proc gtk_menu_new*(): Widget
proc gtk_menu_shell_append*(menu, item: Widget)
proc gtk_menu_shell_insert*(menu, item: Widget; position: cint)
proc gtk_menu_item_new_with_label*(label: cstring): Widget
proc gtk_menu_item_new_with_mnemonic*(label: cstring): Widget
proc gtk_menu_item_set_label*(item: Widget; label: cstring)
proc gtk_menu_item_set_submenu*(item, menu: Widget)
proc gtk_separator_menu_item_new*(): Widget
proc gtk_check_menu_item_new_with_mnemonic*(label: cstring): Widget
proc gtk_check_menu_item_get_active*(item: Widget): cint
proc gtk_check_menu_item_set_active*(item: Widget; active: cint)
proc gtk_radio_menu_item_new_with_mnemonic*(group: pointer; label: cstring): Widget
proc gtk_radio_menu_item_get_group*(item: Widget): pointer

proc gdk_pixbuf_loader_new*(): GObject
proc gdk_pixbuf_loader_write*(loader: GObject; data: cstring; len: csize_t; error: pointer): cint
proc gdk_pixbuf_loader_close*(loader: GObject; error: pointer): cint
proc gdk_pixbuf_loader_get_pixbuf*(loader: GObject): GObject
proc gdk_pixbuf_scale_simple*(source: GObject; width, height, interpolation: cint): GObject
{.pop.}

proc connect*(obj: GObject; signal: string; callback: pointer; data = 0) =
  ## `callback` has to be a cdecl proc with the signature GTK documents for the
  ## signal; it gets `data` as its last argument.
  discard g_signal_connect_data(obj, signal.cstring, callback, cast[pointer](data), nil, 0)

proc onActivate*(item: Widget; callback: ActivateCallback; data = 0) =
  item.connect("activate", cast[pointer](callback), data)

proc separator*(menu: Widget): Widget {.discardable.} =
  result = gtk_separator_menu_item_new()
  gtk_menu_shell_append(menu, result)
