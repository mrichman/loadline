/* macOS menu bar extra: an NSStatusItem showing CPU load, with a menu that
 * summarizes the latest sample.
 *
 * While it is enabled, closing the window only hides it, and the app leaves
 * the Dock (accessory activation policy) until the window is shown again,
 * like other menu bar monitors. webview's window and app delegates are
 * classes it registers at run time, so the two delegate methods this needs
 * (windowShouldClose:, applicationShouldHandleReopen:hasVisibleWindows:) are
 * added to them with class_addMethod. */
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#include "tray.h"

static ll_menu_cb ll_cb;
static NSWindow *ll_window;
static NSString *ll_name;
static NSStatusItem *ll_item;
static NSMenu *ll_menu;
static NSMenuItem *ll_pause_item;
static NSMutableArray<NSMenuItem *> *ll_lines;
static int ll_enabled, ll_paused;
static NSString *ll_title = @"";

enum { LL_TRAY_SHOW = 1000 };

static void ll_show_window(void) {
  [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
  [ll_window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
}

@interface LLTrayTarget : NSObject <NSMenuItemValidation>
@end

@implementation LLTrayTarget
- (void)command:(NSMenuItem *)item {
  if (item.tag == LL_TRAY_SHOW)
    ll_show_window();
  else if (ll_cb)
    ll_cb((int)item.tag);
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
  if (item.tag == LL_CMD_PAUSE) item.title = ll_paused ? @"Resume Updates" : @"Pause Updates";
  return YES;
}
@end

static LLTrayTarget *ll_target;

static BOOL ll_should_close(id self, SEL _cmd, NSWindow *sender) {
  (void)self, (void)_cmd;
  if (!ll_enabled) return YES;
  [sender orderOut:nil];
  [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
  return NO;
}

static BOOL ll_should_reopen(id self, SEL _cmd, NSApplication *app, BOOL visible) {
  (void)self, (void)_cmd, (void)app;
  if (!visible) ll_show_window();
  return YES;
}

static NSMenuItem *ll_add(NSString *title, NSInteger tag, NSString *key) {
  NSMenuItem *item = [ll_menu addItemWithTitle:title action:@selector(command:) keyEquivalent:key];
  item.target = ll_target;
  item.tag = tag;
  return item;
}

static void ll_build_menu(void) {
  ll_menu = [[NSMenu alloc] initWithTitle:ll_name];
  ll_menu.autoenablesItems = NO;
  ll_lines = [NSMutableArray new];
  [ll_menu addItem:[NSMenuItem separatorItem]];
  ll_add([NSString stringWithFormat:@"Show %@", ll_name], LL_TRAY_SHOW, @"");
  ll_pause_item = ll_add(@"Pause Updates", LL_CMD_PAUSE, @"");
  [ll_menu addItem:[NSMenuItem separatorItem]];
  ll_add([NSString stringWithFormat:@"Quit %@", ll_name], LL_CMD_QUIT, @"q");
}

int ll_tray_available(void) { return 1; }

void ll_tray_install(void *window, const char *app_name, const unsigned char *icon_png,
                     long icon_len, ll_menu_cb cb) {
  (void)icon_png, (void)icon_len;
  ll_window = (NSWindow *)window;
  ll_name = [[NSString alloc] initWithUTF8String:app_name];
  ll_cb = cb;
  ll_target = [LLTrayTarget new];
  ll_build_menu();

  // NSWindow and NSApplication look at what their delegate responds to when
  // it is set, so each delegate is set again after its class gains a method.
  id wd = ll_window.delegate;
  if (wd) {
    class_addMethod([wd class], @selector(windowShouldClose:), (IMP)ll_should_close, "c@:@");
    ll_window.delegate = nil;
    ll_window.delegate = wd;
  }
  id ad = NSApp.delegate;
  if (ad) {
    class_addMethod([ad class], @selector(applicationShouldHandleReopen:hasVisibleWindows:),
                    (IMP)ll_should_reopen, "c@:@c");
    NSApp.delegate = nil;
    NSApp.delegate = ad;
  }
}

static void ll_apply_title(void) {
  NSStatusBarButton *button = ll_item.button;
  if (!button) return;
  NSFont *font = [NSFont monospacedDigitSystemFontOfSize:0 weight:NSFontWeightRegular];
  button.attributedTitle = [[[NSAttributedString alloc]
      initWithString:ll_title.length ? [@" " stringByAppendingString:ll_title] : @""
          attributes:@{NSFontAttributeName : font}] autorelease];
}

void ll_tray_set_enabled(int on) {
  ll_enabled = on;
  if (on && !ll_item) {
    ll_item = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    [ll_item retain];
    ll_item.menu = ll_menu;
    NSStatusBarButton *button = ll_item.button;
    NSImage *image = nil;
    if (@available(macOS 11.0, *))
      image = [NSImage imageWithSystemSymbolName:@"waveform.path.ecg"
                        accessibilityDescription:ll_name];
    if (image) {
      image.template = YES;
      button.image = image;
      button.imagePosition = NSImageLeft;
    }
    button.toolTip = ll_name;
    ll_apply_title();
  } else if (!on && ll_item) {
    [[NSStatusBar systemStatusBar] removeStatusItem:ll_item];
    [ll_item release];
    ll_item = nil;
    if (!ll_window.visible) ll_show_window();
  }
}

void ll_tray_update(const char *title, const char *tooltip, const char *const *lines,
                    int nlines, int paused) {
  (void)tooltip;
  ll_paused = paused;
  ll_pause_item.title = paused ? @"Resume Updates" : @"Pause Updates";
  [ll_title release];
  ll_title = [[NSString alloc] initWithUTF8String:title];
  ll_apply_title();

  // The summary lines sit above the first separator; they are disabled items,
  // which AppKit draws in the secondary label color. Updating titles in place
  // keeps an open menu live.
  NSFont *font = [NSFont monospacedDigitSystemFontOfSize:0 weight:NSFontWeightRegular];
  while ((int)ll_lines.count < nlines) {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:@"" action:nil keyEquivalent:@""];
    item.enabled = NO;
    [ll_menu insertItem:item atIndex:(NSInteger)ll_lines.count];
    [ll_lines addObject:item];
    [item release];
  }
  while ((int)ll_lines.count > nlines) {
    [ll_menu removeItem:ll_lines.lastObject];
    [ll_lines removeLastObject];
  }
  for (int i = 0; i < nlines; i++) {
    ll_lines[i].attributedTitle = [[[NSAttributedString alloc]
        initWithString:[NSString stringWithUTF8String:lines[i]]
            attributes:@{NSFontAttributeName : font,
                         NSForegroundColorAttributeName : NSColor.secondaryLabelColor}]
        autorelease];
  }
}

void ll_tray_remove(void) {
  if (ll_item) {
    [[NSStatusBar systemStatusBar] removeStatusItem:ll_item];
    [ll_item release];
    ll_item = nil;
  }
}
