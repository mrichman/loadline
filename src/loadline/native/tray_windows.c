/* Windows notification-area ("system tray") icon.
 *
 * The icon is the exe's own (resource 32512, see winres.nim); the tooltip
 * carries the CPU and memory load. Left click shows the window, right click
 * opens a menu with the latest sample, Show, Pause and Exit. The icon's
 * messages arrive at the main window, whose procedure is wrapped once more
 * (on top of menu_windows.c's wrapper); with the tray on, WM_CLOSE hides the
 * window instead of destroying it. */
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#include <windows.h>
#include <shellapi.h>
#include "tray.h"

#define LL_TRAY_MSG (WM_APP + 0x4C)
#define LL_TRAY_SHOW 1000
#define LL_TRAY_MAX_LINES 8

static ll_menu_cb ll_cb;
static HWND ll_hwnd;
static WNDPROC ll_prev_proc;
static NOTIFYICONDATAW ll_nid;
static UINT ll_taskbar_created;
static int ll_enabled, ll_added, ll_paused, ll_nlines;
static wchar_t ll_name[64];
static wchar_t ll_lines[LL_TRAY_MAX_LINES][128];

static void widen_into(const char *s, wchar_t *out, int cap) {
  if (!MultiByteToWideChar(CP_UTF8, 0, s, -1, out, cap)) out[0] = 0;
  out[cap - 1] = 0;
}

static void show_window(void) {
  ShowWindow(ll_hwnd, IsIconic(ll_hwnd) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(ll_hwnd);
}

static void add_icon(void) {
  ll_added = Shell_NotifyIconW(NIM_ADD, &ll_nid) != FALSE;
}

static void remove_icon(void) {
  if (ll_added) Shell_NotifyIconW(NIM_DELETE, &ll_nid);
  ll_added = 0;
}

static void show_menu(void) {
  HMENU m = CreatePopupMenu();
  for (int i = 0; i < ll_nlines; i++) AppendMenuW(m, MF_STRING | MF_GRAYED, 0, ll_lines[i]);
  if (ll_nlines) AppendMenuW(m, MF_SEPARATOR, 0, NULL);
  wchar_t label[96];
  wsprintfW(label, L"&Show %s", ll_name);
  AppendMenuW(m, MF_STRING, LL_TRAY_SHOW, label);
  SetMenuDefaultItem(m, LL_TRAY_SHOW, FALSE);
  AppendMenuW(m, MF_STRING, LL_CMD_PAUSE, ll_paused ? L"&Resume updates" : L"&Pause updates");
  AppendMenuW(m, MF_SEPARATOR, 0, NULL);
  AppendMenuW(m, MF_STRING, LL_CMD_QUIT, L"E&xit");

  POINT pt;
  GetCursorPos(&pt);
  SetForegroundWindow(ll_hwnd);   /* otherwise the menu won't close on an outside click */
  int cmd = (int)TrackPopupMenu(m, TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY, pt.x, pt.y,
                                0, ll_hwnd, NULL);
  PostMessageW(ll_hwnd, WM_NULL, 0, 0);
  DestroyMenu(m);
  if (cmd == LL_TRAY_SHOW)
    show_window();
  else if (cmd && ll_cb)
    ll_cb(cmd);
}

static LRESULT CALLBACK tray_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  if (msg == LL_TRAY_MSG) {
    switch (LOWORD(lp)) {
    case WM_LBUTTONUP:
    case WM_LBUTTONDBLCLK: show_window(); break;
    case WM_RBUTTONUP:
    case WM_CONTEXTMENU: show_menu(); break;
    }
    return 0;
  }
  if (msg == WM_CLOSE && ll_enabled) {
    ShowWindow(hwnd, SW_HIDE);
    return 0;
  }
  if (msg == WM_DESTROY) remove_icon();
  if (ll_taskbar_created && msg == ll_taskbar_created && ll_enabled) add_icon();   /* Explorer restarted */
  return CallWindowProcW(ll_prev_proc, hwnd, msg, wp, lp);
}

int ll_tray_available(void) { return 1; }

void ll_tray_install(void *window, const char *app_name, const unsigned char *icon_png,
                     long icon_len, ll_menu_cb cb) {
  (void)icon_png; (void)icon_len;
  ll_hwnd = (HWND)window;
  ll_cb = cb;
  widen_into(app_name, ll_name, 64);
  ll_taskbar_created = RegisterWindowMessageW(L"TaskbarCreated");

  ll_nid.cbSize = sizeof ll_nid;
  ll_nid.hWnd = ll_hwnd;
  ll_nid.uID = 1;
  ll_nid.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  ll_nid.uCallbackMessage = LL_TRAY_MSG;
  ll_nid.hIcon = (HICON)LoadImageW(GetModuleHandleW(NULL), MAKEINTRESOURCEW(32512), IMAGE_ICON,
                                   GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON),
                                   LR_DEFAULTCOLOR);
  if (!ll_nid.hIcon) ll_nid.hIcon = LoadIconW(NULL, (LPCWSTR)IDI_APPLICATION);
  lstrcpynW(ll_nid.szTip, ll_name, ARRAYSIZE(ll_nid.szTip));

  ll_prev_proc = (WNDPROC)SetWindowLongPtrW(ll_hwnd, GWLP_WNDPROC, (LONG_PTR)tray_proc);
}

void ll_tray_set_enabled(int on) {
  ll_enabled = on;
  if (on && !ll_added)
    add_icon();
  else if (!on) {
    remove_icon();
    if (!IsWindowVisible(ll_hwnd)) show_window();
  }
}

void ll_tray_update(const char *title, const char *tooltip, const char *const *lines,
                    int nlines, int paused) {
  (void)title;
  ll_paused = paused;
  ll_nlines = nlines < LL_TRAY_MAX_LINES ? nlines : LL_TRAY_MAX_LINES;
  for (int i = 0; i < ll_nlines; i++) widen_into(lines[i], ll_lines[i], 128);
  widen_into(tooltip, ll_nid.szTip, ARRAYSIZE(ll_nid.szTip));
  if (ll_added) Shell_NotifyIconW(NIM_MODIFY, &ll_nid);
}

void ll_tray_remove(void) { remove_icon(); }
