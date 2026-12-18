/* macOS menu bar: the standard app / Edit / View / Window menus.
 *
 * WKWebView relies on the Edit menu for Cut/Copy/Paste/Select All (and
 * Undo), so those items use nil targets and reach the web view through the
 * responder chain. Check marks come from validateMenuItem:, which AppKit calls
 * just before a menu opens. */
#import <Cocoa/Cocoa.h>
#include "menu.h"

static ll_menu_cb ll_cb;
static ll_about_info ll_about;
static int ll_theme, ll_interval = 1000, ll_paused;

@interface LLMenuTarget : NSObject <NSMenuItemValidation>
@end

@implementation LLMenuTarget
- (void)command:(NSMenuItem *)item {
  if (item.tag == LL_CMD_ABOUT) {
    NSString *credits = [NSString stringWithUTF8String:ll_about.comments];
    NSDictionary *attrs = @{NSFontAttributeName : [NSFont systemFontOfSize:11],
                            NSForegroundColorAttributeName : NSColor.secondaryLabelColor};
    NSMutableParagraphStyle *para = [NSMutableParagraphStyle new];
    para.alignment = NSTextAlignmentCenter;
    NSMutableAttributedString *text =
        [[NSMutableAttributedString alloc] initWithString:credits attributes:attrs];
    [text addAttribute:NSParagraphStyleAttributeName value:para range:NSMakeRange(0, text.length)];
    // %s would read the C strings as Mac Roman, turning "©" into "¬©": convert
    // them from UTF-8 first. The icon is passed explicitly because, for a bare
    // binary, the panel would otherwise show the Finder icon of its folder.
    NSString *copyright = [NSString stringWithFormat:@"%@ · %@ License",
                           [NSString stringWithUTF8String:ll_about.copyright],
                           [NSString stringWithUTF8String:ll_about.license]];
    [NSApp orderFrontStandardAboutPanelWithOptions:@{
      NSAboutPanelOptionApplicationIcon : NSApp.applicationIconImage,
      NSAboutPanelOptionApplicationName : [NSString stringWithUTF8String:ll_about.name],
      NSAboutPanelOptionApplicationVersion : [NSString stringWithUTF8String:ll_about.version],
      NSAboutPanelOptionVersion : @"",
      NSAboutPanelOptionCredits : text,
      @"Copyright" : copyright,
    }];
    [NSApp activateIgnoringOtherApps:YES];
    return;
  }
  if (ll_cb) ll_cb((int)item.tag);
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
  switch (item.tag) {
  case LL_CMD_PAUSE:
    item.title = ll_paused ? @"Resume Updates" : @"Pause Updates";
    break;
  case LL_CMD_THEME_SYSTEM: case LL_CMD_THEME_LIGHT: case LL_CMD_THEME_DARK:
    item.state = item.tag - LL_CMD_THEME_SYSTEM == ll_theme ? NSControlStateValueOn
                                                             : NSControlStateValueOff;
    break;
  case LL_CMD_INTERVAL_500: case LL_CMD_INTERVAL_1000:
  case LL_CMD_INTERVAL_2000: case LL_CMD_INTERVAL_5000: {
    static const int ms[] = {500, 1000, 2000, 5000};
    item.state = ms[item.tag - LL_CMD_INTERVAL_500] == ll_interval ? NSControlStateValueOn
                                                                   : NSControlStateValueOff;
    break;
  }
  }
  return YES;
}
@end

static LLMenuTarget *ll_target;

static NSMenuItem *add(NSMenu *menu, NSString *title, int tag, NSString *key) {
  NSMenuItem *item = [menu addItemWithTitle:title action:@selector(command:) keyEquivalent:key];
  item.tag = tag;
  item.target = ll_target;
  return item;
}

/* standard item handled by AppKit or the first responder */
static NSMenuItem *std_item(NSMenu *menu, NSString *title, SEL action, NSString *key,
                            NSEventModifierFlags mods) {
  NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:key];
  if (mods) item.keyEquivalentModifierMask = mods;
  return item;
}

static NSMenu *submenu(NSMenu *bar, NSString *title) {
  NSMenuItem *holder = [bar addItemWithTitle:title action:nil keyEquivalent:@""];
  NSMenu *menu = [[NSMenu alloc] initWithTitle:title];
  holder.submenu = menu;
  return menu;
}

void ll_menu_install(void *window, void *widget, const ll_about_info *about, ll_menu_cb cb) {
  (void)window; (void)widget;
  ll_cb = cb;
  ll_about = *about;
  ll_target = [LLMenuTarget new];
  /* one window, no tabs: drops "Show Tab Bar" & co. from View and Window */
  NSWindow.allowsAutomaticWindowTabbing = NO;
  /* A bare binary (not an .app bundle) has no icon of its own: use the
     embedded one for the Dock and the About panel. */
  if (!NSBundle.mainBundle.bundleIdentifier && about->icon_png && about->icon_len > 0) {
    NSData *png = [NSData dataWithBytes:about->icon_png length:(NSUInteger)about->icon_len];
    NSImage *icon = [[NSImage alloc] initWithData:png];
    if (icon) NSApp.applicationIconImage = icon;
  }
  NSString *name = [NSString stringWithUTF8String:about->name];
  NSMenu *bar = [NSMenu new];

  NSMenu *app = submenu(bar, name);   /* AppKit shows the app name in bold here */
  add(app, [NSString stringWithFormat:@"About %@", name], LL_CMD_ABOUT, @"");
  [app addItem:NSMenuItem.separatorItem];
  add(app, @"Settings…", LL_CMD_SETTINGS, @",");
  [app addItem:NSMenuItem.separatorItem];
  NSMenu *services = [NSMenu new];
  [app addItemWithTitle:@"Services" action:nil keyEquivalent:@""].submenu = services;
  NSApp.servicesMenu = services;
  [app addItem:NSMenuItem.separatorItem];
  std_item(app, [NSString stringWithFormat:@"Hide %@", name], @selector(hide:), @"h", 0);
  std_item(app, @"Hide Others", @selector(hideOtherApplications:), @"h",
           NSEventModifierFlagCommand | NSEventModifierFlagOption);
  std_item(app, @"Show All", @selector(unhideAllApplications:), @"", 0);
  [app addItem:NSMenuItem.separatorItem];
  add(app, [NSString stringWithFormat:@"Quit %@", name], LL_CMD_QUIT, @"q");

  NSMenu *edit = submenu(bar, @"Edit");
  std_item(edit, @"Undo", NSSelectorFromString(@"undo:"), @"z", 0);
  std_item(edit, @"Redo", NSSelectorFromString(@"redo:"), @"z",
           NSEventModifierFlagCommand | NSEventModifierFlagShift);
  [edit addItem:NSMenuItem.separatorItem];
  std_item(edit, @"Cut", @selector(cut:), @"x", 0);
  std_item(edit, @"Copy", @selector(copy:), @"c", 0);
  std_item(edit, @"Paste", @selector(paste:), @"v", 0);
  std_item(edit, @"Select All", @selector(selectAll:), @"a", 0);
  [edit addItem:NSMenuItem.separatorItem];
  add(edit, @"Find Process…", LL_CMD_FIND, @"f");

  NSMenu *view = submenu(bar, @"View");
  add(view, @"Pause Updates", LL_CMD_PAUSE, @"");
  [view addItem:NSMenuItem.separatorItem];
  NSMenu *theme = [[NSMenu alloc] initWithTitle:@"Appearance"];
  add(theme, @"System", LL_CMD_THEME_SYSTEM, @"");
  add(theme, @"Light", LL_CMD_THEME_LIGHT, @"");
  add(theme, @"Dark", LL_CMD_THEME_DARK, @"");
  [view addItemWithTitle:@"Appearance" action:nil keyEquivalent:@""].submenu = theme;
  NSMenu *every = [[NSMenu alloc] initWithTitle:@"Refresh Every"];
  add(every, @"0.5 Seconds", LL_CMD_INTERVAL_500, @"");
  add(every, @"1 Second", LL_CMD_INTERVAL_1000, @"");
  add(every, @"2 Seconds", LL_CMD_INTERVAL_2000, @"");
  add(every, @"5 Seconds", LL_CMD_INTERVAL_5000, @"");
  [view addItemWithTitle:@"Refresh Every" action:nil keyEquivalent:@""].submenu = every;
  [view addItem:NSMenuItem.separatorItem];
  std_item(view, @"Enter Full Screen", @selector(toggleFullScreen:), @"f",
           NSEventModifierFlagCommand | NSEventModifierFlagControl);

  NSMenu *win = submenu(bar, @"Window");
  std_item(win, @"Minimize", @selector(performMiniaturize:), @"m", 0);
  std_item(win, @"Zoom", @selector(performZoom:), @"", 0);
  std_item(win, @"Close", @selector(performClose:), @"w", 0);
  [win addItem:NSMenuItem.separatorItem];
  std_item(win, @"Bring All to Front", @selector(arrangeInFront:), @"", 0);
  NSApp.windowsMenu = win;

  NSApp.mainMenu = bar;
}

void ll_menu_update(int theme, int interval_ms, int paused) {
  ll_theme = theme;
  ll_interval = interval_ms;
  ll_paused = paused;
}
