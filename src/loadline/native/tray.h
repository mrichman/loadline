/* Menu bar extra / system tray icon, one implementation per OS (tray_macos.m,
 * tray_windows.c, tray_gtk.c).
 *
 * While the tray is enabled, closing the window hides it instead of quitting;
 * "Show Loadline" in the tray menu (or clicking the icon, where the platform
 * has a click) brings it back. Pause and Quit go back to Nim through the same
 * callback and command numbers as the menu bar (menu.h). */
#ifndef LL_TRAY_H
#define LL_TRAY_H

#include "menu.h"

/* 0 where there is nowhere to put an icon (Linux without an AppIndicator
 * library). */
int ll_tray_available(void);

/* window: NSWindow* / GtkWindow* / HWND. icon_png: the app icon, used where
 * the platform needs a picture file (Linux). Does not show the icon yet. */
void ll_tray_install(void *window, const char *app_name, const unsigned char *icon_png,
                     long icon_len, ll_menu_cb cb);

/* Shows or removes the icon. Turning it off while the window is hidden shows
 * the window again, so the app can't end up with no way back. */
void ll_tray_set_enabled(int on);

/* title: short text next to the icon (macOS menu bar, Linux panel), e.g.
 * "13%". tooltip: one line (Windows). lines: the read-only summary at the top
 * of the tray menu. */
void ll_tray_update(const char *title, const char *tooltip, const char *const *lines,
                    int nlines, int paused);

/* Removes the icon before exit (Windows otherwise leaves a dead one behind
 * until the mouse passes over it). */
void ll_tray_remove(void);

#endif
