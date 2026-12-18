# Local changes to webview/webview 0.12.0

`webview.h`, `webview.cc` and `LICENSE` are copied from the `0.12.0` tag of
https://github.com/webview/webview (`core/include/webview/webview.h` and
`core/src/webview.cc`), with one change:

1. **GTK `set_size_impl` always failed.** On Linux, `webview_set_size()` applied the
   size and then returned `WEBVIEW_ERROR_INVALID_ARGUMENT` ("Invalid hint")
   for every hint, because the success path had no `return {};`. The patch
   returns success when the hint was handled and keeps the error for unknown
   hints. Search for `loadline patch` in `webview.h`.
