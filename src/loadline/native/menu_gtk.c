/* Linux menu bar (GTK 3): File / View / Help, packed above the web view.
 *
 * webview puts its WebKitWebView straight into the window, so the view is
 * moved into a vertical box under a GtkMenuBar. Window accelerators run
 * before the focused widget sees a key, so Ctrl+Q / Ctrl+, also work while
 * the page has focus. With GTK 4 (no GtkMenuBar) this is a no-op. */
#include <gtk/gtk.h>
#include "menu.h"

#if GTK_MAJOR_VERSION >= 4

void ll_menu_install(void *window, void *widget, const ll_about_info *about, ll_menu_cb cb) {
  (void)window; (void)widget; (void)about; (void)cb;
}
void ll_menu_update(int theme, int interval_ms, int paused) {
  (void)theme; (void)interval_ms; (void)paused;
}

#else

static ll_menu_cb ll_cb;
static ll_about_info ll_about;
static GtkWindow *ll_window;
static GdkPixbuf *ll_logo;
static GtkWidget *ll_items[LL_CMD_ABOUT + 1];
static int ll_syncing;   /* set while ll_menu_update changes check marks */

static void on_activate(GtkMenuItem *item, gpointer data) {
  int cmd = GPOINTER_TO_INT(data);
  if (ll_syncing) return;
  /* radio items also fire for the item being switched off */
  if (GTK_IS_RADIO_MENU_ITEM(item) && !gtk_check_menu_item_get_active(GTK_CHECK_MENU_ITEM(item)))
    return;
  if (cmd == LL_CMD_ABOUT) {
    gtk_show_about_dialog(ll_window,
                          "program-name", ll_about.name,
                          "version", ll_about.version,
                          "comments", ll_about.comments,
                          "copyright", ll_about.copyright,
                          "license-type", GTK_LICENSE_MIT_X11,
                          ll_logo ? "logo" : "logo-icon-name",
                          ll_logo ? (gpointer)ll_logo : (gpointer)"utilities-system-monitor",
                          NULL);
    return;
  }
  if (ll_cb) ll_cb(cmd);
}

static GtkWidget *add(GtkWidget *menu, GtkWidget *item, int cmd, GtkAccelGroup *accel,
                      guint key, GdkModifierType mods) {
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), item);
  if (cmd) {
    g_signal_connect(item, "activate", G_CALLBACK(on_activate), GINT_TO_POINTER(cmd));
    ll_items[cmd] = item;
  }
  if (key) gtk_widget_add_accelerator(item, "activate", accel, key, mods, GTK_ACCEL_VISIBLE);
  return item;
}

static GtkWidget *item(const char *label) { return gtk_menu_item_new_with_mnemonic(label); }

static GtkWidget *submenu(GtkWidget *shell, const char *label) {
  GtkWidget *holder = gtk_menu_item_new_with_mnemonic(label);
  GtkWidget *menu = gtk_menu_new();
  gtk_menu_item_set_submenu(GTK_MENU_ITEM(holder), menu);
  gtk_menu_shell_append(GTK_MENU_SHELL(shell), holder);
  return menu;
}

static void radios(GtkWidget *menu, const char *const *labels, int first, int n) {
  GSList *group = NULL;
  for (int i = 0; i < n; i++) {
    GtkWidget *r = gtk_radio_menu_item_new_with_mnemonic(group, labels[i]);
    group = gtk_radio_menu_item_get_group(GTK_RADIO_MENU_ITEM(r));
    add(menu, r, first + i, NULL, 0, 0);
  }
}

void ll_menu_install(void *window, void *widget, const ll_about_info *about, ll_menu_cb cb) {
  ll_cb = cb;
  ll_about = *about;
  ll_window = GTK_WINDOW(window);
  if (about->icon_png && about->icon_len > 0) {
    GdkPixbufLoader *loader = gdk_pixbuf_loader_new();
    if (gdk_pixbuf_loader_write(loader, about->icon_png, (gsize)about->icon_len, NULL) &&
        gdk_pixbuf_loader_close(loader, NULL)) {
      GdkPixbuf *full = gdk_pixbuf_loader_get_pixbuf(loader);
      gtk_window_set_icon(ll_window, full);   /* taskbar / alt-tab */
      ll_logo = gdk_pixbuf_scale_simple(full, 128, 128, GDK_INTERP_BILINEAR);
    }
    g_object_unref(loader);
  }
  GtkAccelGroup *accel = gtk_accel_group_new();
  gtk_window_add_accel_group(ll_window, accel);
  GtkWidget *bar = gtk_menu_bar_new();

  GtkWidget *file = submenu(bar, "_File");
  add(file, item("_Preferences…"), LL_CMD_SETTINGS, accel, GDK_KEY_comma, GDK_CONTROL_MASK);
  add(file, gtk_separator_menu_item_new(), 0, NULL, 0, 0);
  add(file, item("_Quit"), LL_CMD_QUIT, accel, GDK_KEY_q, GDK_CONTROL_MASK);

  GtkWidget *view = submenu(bar, "_View");
  add(view, gtk_check_menu_item_new_with_mnemonic("_Pause Updates"), LL_CMD_PAUSE, NULL, 0, 0);
  add(view, gtk_separator_menu_item_new(), 0, NULL, 0, 0);
  static const char *const themes[] = {"_System", "_Light", "_Dark"};
  radios(submenu(view, "_Appearance"), themes, LL_CMD_THEME_SYSTEM, 3);
  static const char *const every[] = {"0.5 seconds", "_1 second", "_2 seconds", "_5 seconds"};
  radios(submenu(view, "_Refresh Every"), every, LL_CMD_INTERVAL_500, 4);
  add(view, gtk_separator_menu_item_new(), 0, NULL, 0, 0);
  add(view, item("_Find Process…"), LL_CMD_FIND, accel, GDK_KEY_f, GDK_CONTROL_MASK);

  GtkWidget *help = submenu(bar, "_Help");
  char about_label[160];
  g_snprintf(about_label, sizeof about_label, "_About %s", about->name);
  add(help, item(about_label), LL_CMD_ABOUT, NULL, 0, 0);

  /* window > webview  becomes  window > box > (menu bar, webview) */
  GtkWidget *web = GTK_WIDGET(widget);
  GtkWidget *box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
  g_object_ref(web);
  gtk_container_remove(GTK_CONTAINER(ll_window), web);
  gtk_box_pack_start(GTK_BOX(box), bar, FALSE, FALSE, 0);
  gtk_box_pack_start(GTK_BOX(box), web, TRUE, TRUE, 0);
  g_object_unref(web);
  gtk_container_add(GTK_CONTAINER(ll_window), box);
  gtk_widget_show_all(box);
}

static void set_active(int cmd, int on) {
  if (ll_items[cmd]) gtk_check_menu_item_set_active(GTK_CHECK_MENU_ITEM(ll_items[cmd]), on);
}

void ll_menu_update(int theme, int interval_ms, int paused) {
  ll_syncing = 1;
  set_active(LL_CMD_THEME_SYSTEM + theme, 1);
  int iv = interval_ms <= 500 ? 0 : interval_ms <= 1000 ? 1 : interval_ms <= 2000 ? 2 : 3;
  set_active(LL_CMD_INTERVAL_500 + iv, 1);
  set_active(LL_CMD_PAUSE, paused);
  ll_syncing = 0;
}

#endif
