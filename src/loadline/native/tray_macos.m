/* macOS menu bar extra: an NSStatusItem showing live readings, with a menu that
 * summarizes the latest sample. A left click on a reading
 * opens its panel (panel_macos.m) instead of the menu.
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
#include "panel.h"

static ll_menu_cb ll_cb;
static NSWindow *ll_window;
static NSString *ll_name;
static NSStatusItem *ll_item;
static NSMenu *ll_menu;
static NSMenuItem *ll_pause_item;
static NSMutableArray<NSMenuItem *> *ll_lines;
static int ll_enabled, ll_paused;
static NSString *ll_title = @"";
static NSImage *ll_icon;

enum { LL_TRAY_SHOW = 1000 };

static void ll_show_window(void) {
  [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
  [ll_window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
}

/* The readings, drawn as two-line columns. A subview of the status bar button,
 * so labelColor follows the menu bar's own light or dark appearance. */
@interface LLCellsView : NSView
@property(nonatomic, copy) NSArray<NSArray *> *cells;   /* [top, bottom, rates] */
- (CGFloat)layoutWidth;
- (NSRect)columnRect:(NSString *)label;   /* nil: the network rates; empty when not shown */
@end

static const CGFloat LL_PAD = 4, LL_GAP = 10, LL_DOT = 6, LL_DOT_GAP = 5;

static NSDictionary *ll_attrs(CGFloat size) {
  return @{NSFontAttributeName : [NSFont monospacedDigitSystemFontOfSize:size
                                                                 weight:NSFontWeightRegular],
           NSForegroundColorAttributeName : NSColor.labelColor};
}
static NSDictionary *ll_label_attrs(void) { return ll_attrs(7); }
static NSDictionary *ll_value_attrs(void) { return ll_attrs(12); }
static NSDictionary *ll_rate_attrs(void) { return ll_attrs(10); }

static CGFloat ll_text_width(NSString *s, NSDictionary *attrs) {
  return ceil([s sizeWithAttributes:attrs].width);
}

static void ll_draw_text(NSString *s, NSDictionary *attrs, CGFloat x, CGFloat baseline) {
  NSFont *font = attrs[NSFontAttributeName];
  [s drawAtPoint:NSMakePoint(x, baseline + font.descender) withAttributes:attrs];
}

/* Columns are as wide as their usual widest text, so the item keeps its size
 * from sample to sample. */
static CGFloat ll_cell_width(NSArray *cell) {
  if ([cell[2] boolValue]) {
    NSDictionary *a = ll_rate_attrs();
    CGFloat w = MAX(ll_text_width(cell[0], a), ll_text_width(cell[1], a));
    return LL_DOT + LL_DOT_GAP + MAX(w, ll_text_width(@"9999 KB/s", a));
  }
  return MAX(ll_text_width(cell[0], ll_label_attrs()), ll_text_width(@"100%", ll_value_attrs()));
}

@implementation LLCellsView
- (void)dealloc {
  [_cells release];
  [super dealloc];
}
- (NSView *)hitTest:(NSPoint)point {
  (void)point;
  return nil;   /* clicks belong to the button, which opens the menu */
}
- (CGFloat)layoutWidth {
  CGFloat w = 2 * LL_PAD + LL_GAP * (CGFloat)(self.cells.count - 1);
  for (NSArray *cell in self.cells) w += ll_cell_width(cell);
  return w;
}
- (NSRect)columnRect:(NSString *)label {
  CGFloat x = LL_PAD;
  for (NSArray *cell in self.cells) {
    CGFloat w = ll_cell_width(cell);
    /* Half the gap on each side, so there are no dead spots between columns. */
    if (label ? [cell[0] isEqual:label] : [cell[2] boolValue])
      return NSMakeRect(x - LL_GAP / 2, 0, w + LL_GAP, self.bounds.size.height);
    x += w + LL_GAP;
  }
  return NSZeroRect;
}
- (void)drawRect:(NSRect)dirty {
  (void)dirty;
  CGFloat x = LL_PAD, mid = NSMidY(self.bounds);
  for (NSArray *cell in self.cells) {
    CGFloat w = ll_cell_width(cell);
    if ([cell[2] boolValue]) {
      NSDictionary *a = ll_rate_attrs();
      CGFloat cap = ((NSFont *)a[NSFontAttributeName]).capHeight;
      for (int i = 0; i < 2; i++) {
        CGFloat base = mid + (i == 0 ? 1.5 : -8.5);
        [(i == 0 ? NSColor.systemRedColor : NSColor.systemBlueColor) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x, base + (cap - LL_DOT) / 2, LL_DOT,
                                                           LL_DOT)] fill];
        ll_draw_text(cell[i], a, x + w - ll_text_width(cell[i], a), base);
      }
    } else {
      ll_draw_text(cell[0], ll_label_attrs(), x, mid + 3.5);
      ll_draw_text(cell[1], ll_value_attrs(), x, mid - 8.5);
    }
    x += w + LL_GAP;
  }
}
@end

static LLCellsView *ll_cells;

@interface LLTrayTarget : NSObject <NSMenuItemValidation>
@end

@implementation LLTrayTarget
- (void)command:(NSMenuItem *)item {
  if (item.tag == LL_TRAY_SHOW)
    ll_show_window();
  else if (ll_cb)
    ll_cb((int)item.tag);
}
/* A click on the status item. Anything but a left click on a reading with a panel,
 * VoiceOver's press included, opens the menu. */
- (void)statusClick:(NSStatusBarButton *)button {
  NSEvent *e = NSApp.currentEvent;
  if (e.type == NSEventTypeLeftMouseDown && !(e.modifierFlags & NSEventModifierFlagControl) &&
      e.window == button.window) {
    /* The event itself says the middle of the item wherever the click was
     * (seen on macOS 27), so ask for the pointer's position. */
    CGFloat x = NSEvent.mouseLocation.x;
    NSString *labels[LL_PANEL_COUNT] = {@"CPU", @"RAM", @"SSD", nil};
    for (int kind = 0; kind < LL_PANEL_COUNT; kind++) {
      NSRect col = [ll_cells columnRect:labels[kind]];
      if (NSIsEmptyRect(col)) continue;
      NSRect anchor = [button.window convertRectToScreen:[ll_cells convertRect:col toView:nil]];
      if (x < NSMinX(anchor) || x >= NSMaxX(anchor)) continue;
      ll_panel_toggle(kind, anchor, ^{ ll_show_window(); }, ^{
        ll_show_window();   /* the settings sheet is in the window */
        if (ll_cb) ll_cb(LL_CMD_SETTINGS);
      });
      return;
    }
  }
  ll_panel_close();
  ll_item.menu = ll_menu;   /* with a menu set, the button opens it itself */
  [button performClick:nil];
  ll_item.menu = nil;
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
  ll_cells = [[LLCellsView alloc] initWithFrame:NSZeroRect];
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

/* Readings replace the icon; without any (all switched off, or no sample yet)
 * the icon stays, so there is always something to click. */
static void ll_apply_cells(void) {
  NSStatusBarButton *button = ll_item.button;
  if (!button) return;
  BOOL any = ll_cells.cells.count > 0;
  if (ll_cells.superview != button) {
    ll_cells.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [button addSubview:ll_cells];
  }
  ll_cells.hidden = !any;
  button.image = any ? nil : ll_icon;
  button.title = any || ll_icon ? @"" : ll_name;
  CGFloat length = any ? ll_cells.layoutWidth : NSVariableStatusItemLength;
  if (ll_item.length != length) ll_item.length = length;
  ll_cells.frame = button.bounds;
  button.accessibilityLabel =
      ll_title.length ? [NSString stringWithFormat:@"%@, %@", ll_name, ll_title] : ll_name;
  ll_cells.needsDisplay = YES;
}

void ll_tray_set_cells(const ll_tray_cell *cells, int ncells) {
  NSMutableArray *a = [NSMutableArray arrayWithCapacity:(NSUInteger)ncells];
  for (int i = 0; i < ncells; i++)
    [a addObject:@[ @(cells[i].top), @(cells[i].bottom), @(cells[i].rates != 0) ]];
  ll_cells.cells = a;
  ll_apply_cells();
}

void ll_tray_set_enabled(int on) {
  ll_enabled = on;
  if (on && !ll_item) {
    ll_item = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    [ll_item retain];
    NSStatusBarButton *button = ll_item.button;
    button.target = ll_target;
    button.action = @selector(statusClick:);
    [button sendActionOn:NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown];
    if (!ll_icon) {
      if (@available(macOS 11.0, *))
        ll_icon = [[NSImage imageWithSystemSymbolName:@"waveform.path.ecg"
                             accessibilityDescription:ll_name] retain];
      ll_icon.template = YES;
    }
    button.toolTip = ll_name;
    ll_apply_cells();
  } else if (!on && ll_item) {
    ll_panel_close();
    [ll_cells removeFromSuperview];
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
  ll_apply_cells();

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
