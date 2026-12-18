/* Native menu bar, one implementation per OS (menu_macos.m, menu_gtk.c,
 * menu_windows.c). Menu commands go back to Nim through a callback; About is
 * shown natively by each implementation. */
#ifndef LL_MENU_H
#define LL_MENU_H

/* keep in sync with MenuCommand in menu.nim */
enum {
  LL_CMD_SETTINGS = 1, LL_CMD_QUIT, LL_CMD_PAUSE,
  LL_CMD_THEME_SYSTEM, LL_CMD_THEME_LIGHT, LL_CMD_THEME_DARK,
  LL_CMD_INTERVAL_500, LL_CMD_INTERVAL_1000, LL_CMD_INTERVAL_2000, LL_CMD_INTERVAL_5000,
  LL_CMD_FIND, LL_CMD_ABOUT
};

typedef void (*ll_menu_cb)(int cmd);

typedef struct {
  const char *name, *version, *comments, *copyright, *license;
  const unsigned char *icon_png;   /* app icon for About boxes and unbundled runs */
  long icon_len;
} ll_about_info;

/* window: NSWindow* / GtkWindow* / HWND; widget: the web view widget (GTK only) */
void ll_menu_install(void *window, void *widget, const ll_about_info *about, ll_menu_cb cb);
/* theme: 0 system, 1 light, 2 dark */
void ll_menu_update(int theme, int interval_ms, int paused);

#endif
