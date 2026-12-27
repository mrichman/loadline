/* Linux tray icon through AppIndicator (StatusNotifierItem), which KDE,
 * Cinnamon, XFCE, MATE, Budgie and GNOME with the AppIndicator extension
 * show in their panels.
 *
 * The library is loaded with dlopen, so Loadline neither links against it
 * nor needs it installed: without libayatana-appindicator3 (or the older
 * libappindicator3) ll_tray_available() returns 0 and the UI hides the
 * setting. AppIndicator has no click callback, only a menu, so "Show
 * Loadline" lives in the menu. */
#include <dlfcn.h>
#include <gtk/gtk.h>
#include "tray.h"

#if GTK_MAJOR_VERSION >= 4

int ll_tray_available(void) { return 0; }
void ll_tray_install(void *window, const char *app_name, const unsigned char *icon_png,
                     long icon_len, ll_menu_cb cb) {
  (void)window; (void)app_name; (void)icon_png; (void)icon_len; (void)cb;
}
void ll_tray_set_enabled(int on) { (void)on; }
void ll_tray_update(const char *title, const char *tooltip, const char *const *lines,
                    int nlines, int paused) {
  (void)title; (void)tooltip; (void)lines; (void)nlines; (void)paused;
}
void ll_tray_remove(void) {}

#else

/* The few AppIndicator entry points used, resolved at run time. */
typedef struct _AppIndicator AppIndicator;
enum { LL_AI_CATEGORY_APPLICATION_STATUS = 0 };
enum { LL_AI_STATUS_PASSIVE = 0, LL_AI_STATUS_ACTIVE = 1 };
static struct {
  AppIndicator *(*new_with_path)(const gchar *, const gchar *, int, const gchar *);
  void (*set_status)(AppIndicator *, int);
  void (*set_menu)(AppIndicator *, GtkMenu *);
  void (*set_label)(AppIndicator *, const gchar *, const gchar *);
  void (*set_title)(AppIndicator *, const gchar *);
} ai;
static int ll_loaded = -1;   /* -1 not tried yet, 0 missing, 1 loaded */

static ll_menu_cb ll_cb;
static GtkWindow *ll_window;
static AppIndicator *ll_indicator;
static GtkWidget *ll_menu, *ll_pause_item, *ll_lines_sep;
static GPtrArray *ll_lines;
static int ll_enabled, ll_paused;

static int load_appindicator(void) {
  if (ll_loaded >= 0) return ll_loaded;
  static const char *const libs[] = {"libayatana-appindicator3.so.1",
                                     "libappindicator3.so.1"};
  void *h = NULL;
  for (size_t i = 0; i < G_N_ELEMENTS(libs) && !h; i++) h = dlopen(libs[i], RTLD_LAZY);
  if (h) {
    ai.new_with_path = dlsym(h, "app_indicator_new_with_path");
    ai.set_status = dlsym(h, "app_indicator_set_status");
    ai.set_menu = dlsym(h, "app_indicator_set_menu");
    ai.set_label = dlsym(h, "app_indicator_set_label");
    ai.set_title = dlsym(h, "app_indicator_set_title");
  }
  ll_loaded = h && ai.new_with_path && ai.set_status && ai.set_menu && ai.set_label;
  return ll_loaded;
}

int ll_tray_available(void) { return load_appindicator(); }

static void show_window(void) {
  gtk_widget_show(GTK_WIDGET(ll_window));
  gtk_window_present(ll_window);
}

static void on_show(GtkMenuItem *item, gpointer data) {
  (void)item; (void)data;
  show_window();
}

static void on_command(GtkMenuItem *item, gpointer data) {
  (void)item;
  if (ll_cb) ll_cb(GPOINTER_TO_INT(data));
}

/* With the tray on, closing the window hides it; returning TRUE stops GTK
 * from destroying it (which would end webview's main loop). */
static gboolean on_delete(GtkWidget *w, GdkEvent *e, gpointer data) {
  (void)e; (void)data;
  if (!ll_enabled) return FALSE;
  gtk_widget_hide(w);
  return TRUE;
}

static GtkWidget *add_item(const char *label, GCallback cb, int cmd) {
  GtkWidget *item = gtk_menu_item_new_with_label(label);
  g_signal_connect(item, "activate", cb, GINT_TO_POINTER(cmd));
  gtk_menu_shell_append(GTK_MENU_SHELL(ll_menu), item);
  return item;
}

/* The icon is the app icon written to a per-user cache folder, because
 * AppIndicator takes an icon name plus a folder to look in, not pixels. */
static char *write_icon(const unsigned char *png, long len) {
  char *dir = g_build_filename(g_get_user_cache_dir(), "loadline", NULL);
  char *file = g_build_filename(dir, "loadline-tray.png", NULL);
  int ok = g_mkdir_with_parents(dir, 0700) == 0 &&
           g_file_set_contents(file, (const char *)png, len, NULL);
  g_free(file);
  if (!ok) {
    g_free(dir);
    return NULL;
  }
  return dir;
}

void ll_tray_install(void *window, const char *app_name, const unsigned char *icon_png,
                     long icon_len, ll_menu_cb cb) {
  ll_window = GTK_WINDOW(window);
  ll_cb = cb;
  g_signal_connect(ll_window, "delete-event", G_CALLBACK(on_delete), NULL);
  if (!load_appindicator()) return;

  char *icon_dir = icon_png && icon_len > 0 ? write_icon(icon_png, icon_len) : NULL;
  ll_indicator = ai.new_with_path("loadline", icon_dir ? "loadline-tray" : "utilities-system-monitor",
                                  LL_AI_CATEGORY_APPLICATION_STATUS, icon_dir ? icon_dir : "");
  g_free(icon_dir);
  if (ai.set_title) ai.set_title(ll_indicator, app_name);

  ll_menu = gtk_menu_new();
  ll_lines = g_ptr_array_new();
  ll_lines_sep = gtk_separator_menu_item_new();
  gtk_menu_shell_append(GTK_MENU_SHELL(ll_menu), ll_lines_sep);
  char label[160];
  g_snprintf(label, sizeof label, "Show %s", app_name);
  add_item(label, G_CALLBACK(on_show), 0);
  ll_pause_item = add_item("Pause Updates", G_CALLBACK(on_command), LL_CMD_PAUSE);
  gtk_menu_shell_append(GTK_MENU_SHELL(ll_menu), gtk_separator_menu_item_new());
  g_snprintf(label, sizeof label, "Quit %s", app_name);
  add_item(label, G_CALLBACK(on_command), LL_CMD_QUIT);
  gtk_widget_show_all(ll_menu);
  ai.set_menu(ll_indicator, GTK_MENU(ll_menu));
}

void ll_tray_set_enabled(int on) {
  ll_enabled = on && ll_indicator;
  if (ll_indicator)
    ai.set_status(ll_indicator, on ? LL_AI_STATUS_ACTIVE : LL_AI_STATUS_PASSIVE);
  if (!ll_enabled && ll_window && !gtk_widget_get_visible(GTK_WIDGET(ll_window))) show_window();
}

void ll_tray_update(const char *title, const char *tooltip, const char *const *lines,
                    int nlines, int paused) {
  (void)tooltip;
  if (!ll_indicator) return;
  /* The second string is a width guide; the title is already padded. */
  ai.set_label(ll_indicator, title, title);
  if (paused != ll_paused) {
    gtk_menu_item_set_label(GTK_MENU_ITEM(ll_pause_item),
                            paused ? "Resume Updates" : "Pause Updates");
  }
  ll_paused = paused;
  while ((int)ll_lines->len < nlines) {
    GtkWidget *item = gtk_menu_item_new_with_label("");
    gtk_widget_set_sensitive(item, FALSE);
    gtk_menu_shell_insert(GTK_MENU_SHELL(ll_menu), item, (gint)ll_lines->len);
    gtk_widget_show(item);
    g_ptr_array_add(ll_lines, item);
  }
  while ((int)ll_lines->len > nlines) {
    GtkWidget *item = g_ptr_array_remove_index(ll_lines, ll_lines->len - 1);
    gtk_widget_destroy(item);
  }
  for (int i = 0; i < nlines; i++)
    gtk_menu_item_set_label(GTK_MENU_ITEM(g_ptr_array_index(ll_lines, i)), lines[i]);
  gtk_widget_set_visible(ll_lines_sep, nlines > 0);
}

void ll_tray_remove(void) {
  if (ll_indicator) ai.set_status(ll_indicator, LL_AI_STATUS_PASSIVE);
}

#endif
