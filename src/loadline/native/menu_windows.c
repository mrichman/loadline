/* Windows menu bar: File / View / Help on the webview's top-level window.
 *
 * Menu clicks arrive as WM_COMMAND on that window, so its window procedure
 * is wrapped: menu commands are handled here, everything else goes on to
 * webview's own procedure.
 * Shortcut text after \t is a hint only: the keys are handled by the page,
 * which has keyboard focus. */
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#include <windows.h>
#include "menu.h"

static ll_menu_cb ll_cb;
static ll_about_info ll_about;
static HMENU ll_bar, ll_view, ll_theme, ll_every;
static HWND ll_hwnd;
static WNDPROC ll_prev_proc;

static wchar_t *widen(const char *s) {
  int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, NULL, 0);
  wchar_t *w = (wchar_t *)HeapAlloc(GetProcessHeap(), 0, (size_t)n * sizeof(wchar_t));
  MultiByteToWideChar(CP_UTF8, 0, s, -1, w, n);
  return w;
}

static void show_about(void) {
  char text[1024];
  wsprintfA(text, "%s %s\n\n%s\n\n%s\nLicense: %s", ll_about.name, ll_about.version,
            ll_about.comments, ll_about.copyright, ll_about.license);
  wchar_t *body = widen(text), *title;
  char t[160];
  wsprintfA(t, "About %s", ll_about.name);
  title = widen(t);
  MessageBoxW(ll_hwnd, body, title, MB_OK | MB_ICONINFORMATION);
  HeapFree(GetProcessHeap(), 0, body);
  HeapFree(GetProcessHeap(), 0, title);
}

static LRESULT CALLBACK menu_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  if (msg == WM_COMMAND && HIWORD(wp) == 0 && lp == 0) {   /* from a menu */
    int cmd = LOWORD(wp);
    if (cmd == LL_CMD_ABOUT) { show_about(); return 0; }
    if (cmd >= LL_CMD_SETTINGS && cmd <= LL_CMD_FIND) {
      if (ll_cb) ll_cb(cmd);
      return 0;
    }
  }
  return CallWindowProcW(ll_prev_proc, hwnd, msg, wp, lp);
}

void ll_menu_install(void *window, void *widget, const ll_about_info *about, ll_menu_cb cb) {
  (void)widget;
  ll_cb = cb;
  ll_about = *about;
  ll_hwnd = (HWND)window;
  ll_bar = CreateMenu();

  HMENU file = CreatePopupMenu();
  AppendMenuW(file, MF_STRING, LL_CMD_SETTINGS, L"&Settings…\tCtrl+,");
  AppendMenuW(file, MF_SEPARATOR, 0, NULL);
  AppendMenuW(file, MF_STRING, LL_CMD_QUIT, L"E&xit\tAlt+F4");
  AppendMenuW(ll_bar, MF_POPUP, (UINT_PTR)file, L"&File");

  ll_view = CreatePopupMenu();
  AppendMenuW(ll_view, MF_STRING, LL_CMD_PAUSE, L"&Pause updates\tSpace");
  AppendMenuW(ll_view, MF_SEPARATOR, 0, NULL);
  ll_theme = CreatePopupMenu();
  AppendMenuW(ll_theme, MF_STRING, LL_CMD_THEME_SYSTEM, L"&System");
  AppendMenuW(ll_theme, MF_STRING, LL_CMD_THEME_LIGHT, L"&Light");
  AppendMenuW(ll_theme, MF_STRING, LL_CMD_THEME_DARK, L"&Dark");
  AppendMenuW(ll_view, MF_POPUP, (UINT_PTR)ll_theme, L"&Theme");
  ll_every = CreatePopupMenu();
  AppendMenuW(ll_every, MF_STRING, LL_CMD_INTERVAL_500, L"0.5 seconds");
  AppendMenuW(ll_every, MF_STRING, LL_CMD_INTERVAL_1000, L"&1 second");
  AppendMenuW(ll_every, MF_STRING, LL_CMD_INTERVAL_2000, L"&2 seconds");
  AppendMenuW(ll_every, MF_STRING, LL_CMD_INTERVAL_5000, L"&5 seconds");
  AppendMenuW(ll_view, MF_POPUP, (UINT_PTR)ll_every, L"&Refresh every");
  AppendMenuW(ll_view, MF_SEPARATOR, 0, NULL);
  AppendMenuW(ll_view, MF_STRING, LL_CMD_FIND, L"&Find process…\tCtrl+F");
  AppendMenuW(ll_bar, MF_POPUP, (UINT_PTR)ll_view, L"&View");

  HMENU help = CreatePopupMenu();
  char label[160];
  wsprintfA(label, "&About %s", about->name);
  wchar_t *wlabel = widen(label);
  AppendMenuW(help, MF_STRING, LL_CMD_ABOUT, wlabel);
  HeapFree(GetProcessHeap(), 0, wlabel);
  AppendMenuW(ll_bar, MF_POPUP, (UINT_PTR)help, L"&Help");

  SetMenu(ll_hwnd, ll_bar);
  ll_prev_proc = (WNDPROC)SetWindowLongPtrW(ll_hwnd, GWLP_WNDPROC, (LONG_PTR)menu_proc);
}

void ll_menu_update(int theme, int interval_ms, int paused) {
  if (!ll_bar) return;
  CheckMenuRadioItem(ll_theme, LL_CMD_THEME_SYSTEM, LL_CMD_THEME_DARK,
                     LL_CMD_THEME_SYSTEM + theme, MF_BYCOMMAND);
  int iv = interval_ms <= 500 ? 0 : interval_ms <= 1000 ? 1 : interval_ms <= 2000 ? 2 : 3;
  CheckMenuRadioItem(ll_every, LL_CMD_INTERVAL_500, LL_CMD_INTERVAL_5000,
                     LL_CMD_INTERVAL_500 + iv, MF_BYCOMMAND);
  CheckMenuItem(ll_view, LL_CMD_PAUSE, MF_BYCOMMAND | (paused ? MF_CHECKED : MF_UNCHECKED));
}
