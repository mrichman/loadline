/* The CPU, RAM, disk and network panels of the macOS menu bar item: one view that draws
 * everything, in a borderless panel that doesn't activate the app (activating would bring
 * the main window forward too). It closes on a click elsewhere, Esc, or a
 * switch to another app or space. */
#import <Cocoa/Cocoa.h>
#include <libproc.h>
#include <stdatomic.h>
#include "panel.h"

static const CGFloat LL_W = 300, LL_M = 12, LL_ROW = 22;

/* What one panel shows. */
@interface LLPanelData : NSObject
@property(nonatomic, copy) NSString *title, *total, *upPeak, *downPeak;
@property(nonatomic) int maxHistory;
@property(nonatomic) BOOL bar;
@property(nonatomic, copy) NSArray<NSNumber *> *history, *up, *down;
@property(nonatomic, copy) NSArray<NSArray *> *parts, *cores, *grid;   /* [percent, color] */
@property(nonatomic, copy) NSArray<NSArray *> *speeds, *facts, *details, *sections, *loads,
    *procs;   /* [label, value, color, pid, symbol, value2] */
@end

@implementation LLPanelData
- (void)dealloc {
  [_title release], [_total release], [_history release], [_parts release], [_cores release];
  [_grid release], [_speeds release], [_up release], [_down release], [_upPeak release], [_downPeak release];
  [_facts release], [_details release], [_sections release], [_loads release], [_procs release];
  [super dealloc];
}
@end

@interface LLPanelView : NSView
@property(nonatomic, retain) LLPanelData *data;
- (CGFloat)layout:(BOOL)draw;
@end

@interface LLPanelWindow : NSPanel
@end

static LLPanelData *ll_data[LL_PANEL_COUNT];
static int ll_shown;   /* the kind in the panel */
static _Atomic int ll_open_kind = -1;
static LLPanelView *ll_view;
static LLPanelWindow *ll_panel;
static NSScrollView *ll_scroll;
static NSRect ll_anchor;
static NSMutableArray *ll_monitors, *ll_observers;
static void (^ll_on_window)(void);
static void (^ll_on_settings)(void);

static NSColor *ll_color(int c) {
  switch (c) {
    case LL_PC_RED: return NSColor.systemRedColor;
    case LL_PC_BLUE: return NSColor.systemBlueColor;
    case LL_PC_GRAY: return NSColor.systemGrayColor;
    case LL_PC_TEAL: return NSColor.systemTealColor;
    case LL_PC_INDIGO: return NSColor.systemIndigoColor;
    case LL_PC_ORANGE: return NSColor.systemOrangeColor;
    case LL_PC_PINK: return NSColor.systemPinkColor;
    case LL_PC_GREEN: return NSColor.systemGreenColor;
    default: return NSColor.labelColor;
  }
}

enum { LL_LEFT, LL_CENTER, LL_RIGHT };

/* Draws one line, truncated to `w`; `x` is the left, middle or right edge. */
static void ll_text(NSString *s, CGFloat x, CGFloat y, CGFloat w, int align, CGFloat size,
                    NSFontWeight weight, NSColor *color) {
  NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle new] autorelease];
  ps.lineBreakMode = NSLineBreakByTruncatingTail;
  ps.alignment = align == LL_LEFT ? NSTextAlignmentLeft
                 : align == LL_RIGHT ? NSTextAlignmentRight : NSTextAlignmentCenter;
  NSFont *font = [NSFont monospacedDigitSystemFontOfSize:size weight:weight];
  CGFloat left = align == LL_LEFT ? x : align == LL_RIGHT ? x - w : x - w / 2;
  [s drawInRect:NSMakeRect(left, y, w, ceil(size * 1.4))
      withAttributes:@{NSFontAttributeName : font, NSForegroundColorAttributeName : color,
                       NSParagraphStyleAttributeName : ps}];
}

static void ll_round(NSRect r, CGFloat radius) {
  [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
}

/* A section title between two hairlines. */
static void ll_heading(NSString *s, CGFloat y) {
  NSFont *font = [NSFont systemFontOfSize:11.5];
  CGFloat half = ceil([s sizeWithAttributes:@{NSFontAttributeName : font}].width) / 2 + 10;
  ll_text(s, LL_W / 2, y, LL_W, LL_CENTER, 11.5, NSFontWeightRegular, NSColor.secondaryLabelColor);
  [NSColor.separatorColor setFill];
  NSRectFillUsingOperation(NSMakeRect(LL_M, y + 8, LL_W / 2 - half - LL_M, 1), NSCompositingOperationSourceOver);
  NSRectFillUsingOperation(NSMakeRect(LL_W / 2 + half, y + 8, LL_W / 2 - half - LL_M, 1), NSCompositingOperationSourceOver);
}

static void ll_symbol(NSString *name, NSRect box) {
  if (@available(macOS 11.0, *)) {
    NSImage *img = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
    if (!img) return;
    NSSize s = img.size;
    CGFloat k = MIN(box.size.width / s.width, box.size.height / s.height);
    NSRect r = NSMakeRect(NSMidX(box) - s.width * k / 2, NSMidY(box) - s.height * k / 2,
                          s.width * k, s.height * k);
    /* Tint through a separate image: SourceAtop in the view would hit everything below. */
    NSColor *tint = NSColor.secondaryLabelColor;
    NSImage *tinted = [NSImage imageWithSize:r.size flipped:NO drawingHandler:^BOOL(NSRect b) {
      [img drawInRect:b];
      [tint set];
      NSRectFillUsingOperation(b, NSCompositingOperationSourceIn);
      return YES;
    }];
    [tinted drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
              fraction:1 respectFlipped:YES hints:nil];
  }
}

/* [name, icon] to show for a process: the app's own, or else the process name
 * and the icon of its program file. */
static NSArray *ll_proc_look(int pid, NSString *name) {
  static NSMutableDictionary *cache;
  if (!cache) cache = [NSMutableDictionary new];
  NSString *key = [NSString stringWithFormat:@"%d %@", pid, name];   /* PIDs get reused */
  if (cache[key]) return cache[key];
  NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
  NSImage *icon = app.icon;
  if (!icon) {
    char path[PROC_PIDPATHINFO_MAXSIZE];
    NSString *file = proc_pidpath(pid, path, sizeof path) > 0
                         ? [NSFileManager.defaultManager stringWithFileSystemRepresentation:path
                                                                                     length:strlen(path)]
                         : @"/usr/bin/true";   /* the plain executable icon */
    icon = [NSWorkspace.sharedWorkspace iconForFile:file];
  }
  if (cache.count > 100) [cache removeAllObjects];
  /* MediaRemoteUIService's display name is one invisible formatting character,
   * which controlCharacterSet includes. */
  NSMutableCharacterSet *blank = [[NSCharacterSet.whitespaceAndNewlineCharacterSet mutableCopy] autorelease];
  [blank formUnionWithCharacterSet:NSCharacterSet.controlCharacterSet];
  NSString *shown = [app.localizedName stringByTrimmingCharactersInSet:blank];
  NSArray *look = @[ shown.length ? shown : name,
                     icon ? icon : [[NSImage new] autorelease] ];
  cache[key] = look;
  return look;
}

@implementation LLPanelView
- (void)dealloc {
  [_data release];
  [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
  (void)dirty;
  /* The material alone lets a bright window behind it wash out the gray text. */
  [[NSColor.windowBackgroundColor colorWithAlphaComponent:0.85] setFill];
  NSRectFillUsingOperation(self.bounds, NSCompositingOperationSourceOver);
  [self layout:YES];
}

- (void)drawRing:(NSPoint)c {
  const CGFloat radius = 47, width = 10;
  NSBezierPath *track = [NSBezierPath bezierPath];
  [track appendBezierPathWithArcWithCenter:c radius:radius startAngle:0 endAngle:360];
  track.lineWidth = width;
  [[NSColor.systemGrayColor colorWithAlphaComponent:0.45] setStroke];
  [track stroke];
  /* The view is flipped, so growing angles run clockwise from the top (-90°). */
  CGFloat a = -90;
  for (NSArray *part in self.data.parts) {
    CGFloat sweep = MIN(360, [part[0] doubleValue] * 3.6);
    if (sweep > 0.5) {
      NSBezierPath *arc = [NSBezierPath bezierPath];
      [arc appendBezierPathWithArcWithCenter:c radius:radius startAngle:a endAngle:a + sweep];
      arc.lineWidth = width;
      [ll_color([part[1] intValue]) setStroke];
      [arc stroke];
    }
    a += sweep;
  }
  ll_text(self.data.total, c.x, c.y - 11, 80, LL_CENTER, 17, NSFontWeightSemibold, NSColor.labelColor);
}

/* Values in % of the height, newest at the right edge; `down` hangs the chart
 * from the top of the rect. */
- (void)drawChart:(NSArray<NSNumber *> *)values in:(NSRect)r color:(NSColor *)color down:(BOOL)down {
  NSUInteger n = values.count;
  if (n < 2) return;
  CGFloat base = down ? NSMinY(r) : NSMaxY(r), sign = down ? 1 : -1;
  CGFloat step = r.size.width / (self.data.maxHistory - 1), x = NSMaxX(r) - step * (n - 1);
  NSBezierPath *line = [NSBezierPath bezierPath];
  for (NSUInteger i = 0; i < n; i++) {
    double v = MAX(0, MIN(100, values[i].doubleValue));
    NSPoint p = NSMakePoint(x + step * i, base + sign * (1 + (r.size.height - 1) * v / 100));
    if (i == 0) [line moveToPoint:p]; else [line lineToPoint:p];
  }
  NSBezierPath *area = [[line copy] autorelease];
  [area lineToPoint:NSMakePoint(NSMaxX(r), base)];
  [area lineToPoint:NSMakePoint(x, base)];
  [area closePath];
  line.lineJoinStyle = NSLineJoinStyleRound;   /* spikes would grow long miters */
  [[color colorWithAlphaComponent:0.55] setFill];
  [area fill];
  [color setStroke];
  [line stroke];
}

- (void)drawCores:(NSRect)r {
  NSUInteger n = self.data.cores.count;
  CGFloat gap = n > 32 ? 1 : 2, w = (r.size.width - gap * (n - 1)) / n;
  for (NSUInteger i = 0; i < n; i++) {
    NSRect slot = NSMakeRect(r.origin.x + (w + gap) * i, r.origin.y, w, r.size.height);
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:slot xRadius:MIN(3, w / 2) yRadius:MIN(3, w / 2)] addClip];
    [[NSColor.systemGrayColor colorWithAlphaComponent:0.18] setFill];
    NSRectFillUsingOperation(slot, NSCompositingOperationSourceOver);
    CGFloat h = r.size.height * MIN(100, [self.data.cores[i][0] doubleValue]) / 100;
    [ll_color([self.data.cores[i][1] intValue]) setFill];
    ll_round(NSMakeRect(slot.origin.x, NSMaxY(slot) - h, w, h), MIN(2, h / 2));
    [NSGraphicsContext restoreGraphicsState];
  }
}

- (void)drawBar:(NSRect)r {
  [NSGraphicsContext saveGraphicsState];
  [[NSBezierPath bezierPathWithRoundedRect:r xRadius:3 yRadius:3] addClip];
  [[NSColor.systemGrayColor colorWithAlphaComponent:0.45] setFill];
  NSRectFillUsingOperation(r, NSCompositingOperationSourceOver);
  CGFloat x = r.origin.x;
  for (NSArray *part in self.data.parts) {
    CGFloat w = r.size.width * [part[0] doubleValue] / 100;
    [ll_color([part[1] intValue]) setFill];
    NSRectFill(NSMakeRect(x, r.origin.y, w, r.size.height));
    x += w;
  }
  [NSGraphicsContext restoreGraphicsState];
}

- (void)drawGrid:(NSRect)r {
  const int cols = 30, rows = 3;
  CGFloat gap = 2, w = (r.size.width - gap * (cols - 1)) / cols, h = (r.size.height - gap * (rows - 1)) / rows;
  for (NSUInteger i = 0; i < self.data.grid.count && i < cols * rows; i++) {
    int color = [self.data.grid[i][1] intValue];
    [(color == LL_PC_GRAY ? [NSColor.systemGrayColor colorWithAlphaComponent:0.25] : ll_color(color)) setFill];
    ll_round(NSMakeRect(r.origin.x + (w + gap) * (i % cols), r.origin.y + (h + gap) * (i / cols), w, h), 1.5);
  }
}

/* Upload and download in large figures, each beside an arrow in a tile. */
- (void)drawSpeeds:(CGFloat)y {
  int i = 0;
  for (NSArray *s in self.data.speeds) {
    NSColor *color = ll_color([s[2] intValue]);
    NSRect tile = NSMakeRect(LL_M + 5, y + 14 + 47 * i, 28, 28);
    [[color colorWithAlphaComponent:0.18] setFill];
    ll_round(tile, 5);
    ll_text(i == 0 ? @"↑" : @"↓", NSMidX(tile), tile.origin.y + 3, 28, LL_CENTER, 17, NSFontWeightSemibold, color);
    NSFont *font = [NSFont monospacedDigitSystemFontOfSize:20 weight:NSFontWeightBold];
    CGFloat w = ceil([s[1] sizeWithAttributes:@{NSFontAttributeName : font}].width) + 1;
    ll_text(s[1], 53, tile.origin.y - 4, w, LL_LEFT, 20, NSFontWeightBold, color);
    ll_text(s[4], 53 + w + 4, tile.origin.y + 5, 50, LL_LEFT, 11.5, NSFontWeightSemibold, color);
    ll_text(s[0], 53, tile.origin.y + 19, 90, LL_LEFT, 11.5, NSFontWeightRegular, NSColor.secondaryLabelColor);
    i++;
  }
}

/* A value with line breaks makes its row taller. */
- (CGFloat)rows:(NSArray<NSArray *> *)rows at:(CGFloat)y draw:(BOOL)draw {
  for (NSArray *row in rows) {
    NSArray<NSString *> *lines = [row[1] componentsSeparatedByString:@"\n"];
    if (draw) {
      CGFloat x = LL_M;
      if ([row[2] intValue] != LL_PC_NONE) {
        [ll_color([row[2] intValue]) setFill];
        ll_round(NSMakeRect(x, y + 5, 10, 10), 3);
        x += 18;
      }
      NSFont *font = [NSFont monospacedDigitSystemFontOfSize:12.5 weight:NSFontWeightRegular];
      CGFloat w = ceil([row[0] sizeWithAttributes:@{NSFontAttributeName : font}].width) + 1;
      ll_text(row[0], x, y + 1, w, LL_LEFT, 12.5, NSFontWeightRegular, NSColor.labelColor);
      for (NSUInteger i = 0; i < lines.count; i++)
        ll_text(lines[i], LL_W - LL_M, y + 1 + 16 * i, LL_W - LL_M - x - w - 6, LL_RIGHT, 12.5,
                NSFontWeightSemibold, NSColor.labelColor);
    }
    y += LL_ROW + 16 * (lines.count - 1);
  }
  return y;
}

/* Lays everything out from the top and returns the height it takes; sections
 * the machine has no data for are left out. */
- (CGFloat)layout:(BOOL)draw {
  NSColor *text = NSColor.labelColor, *dim = NSColor.secondaryLabelColor;
  CGFloat y = 12;
  if (draw) ll_text(self.data.title, LL_W / 2, y, 200, LL_CENTER, 14, NSFontWeightSemibold, text);
  y += 34;

  if (draw) {
    if (self.data.speeds.count) [self drawSpeeds:y];
    else [self drawRing:NSMakePoint(81, y + 60)];
    CGFloat fy = y + 60 - 29 * self.data.facts.count / 2.0;
    for (NSArray *f in self.data.facts) {
      ll_symbol(f[4], NSMakeRect(154, fy + 6, 14, 14));
      ll_text(f[1], 178, fy, LL_W - 178 - 4, LL_LEFT, 12.5, NSFontWeightSemibold, text);
      ll_text(f[0], 178, fy + 15, 110, LL_LEFT, 9, NSFontWeightRegular, dim);
      fy += 29;
    }
  }
  y += 134;

  if (draw) ll_heading(@"Usage history", y);
  y += 22;
  CGFloat cw = LL_W - 2 * LL_M;
  if (self.data.up.count) {
    if (draw) {
      [self drawChart:self.data.up in:NSMakeRect(LL_M, y, cw, 44) color:NSColor.systemRedColor down:NO];
      [self drawChart:self.data.down in:NSMakeRect(LL_M, y + 44, cw, 44) color:NSColor.systemBlueColor down:YES];
      ll_text(self.data.upPeak, LL_M + 2, y, 100, LL_LEFT, 9, NSFontWeightRegular, text);
      ll_text(self.data.downPeak, LL_M + 2, y + 76, 100, LL_LEFT, 9, NSFontWeightRegular, text);
    }
    y += 96;
  } else {
    if (draw) [self drawChart:self.data.history in:NSMakeRect(LL_M, y, cw, 64) color:NSColor.systemBlueColor down:NO];
    y += 68;
  }
  if (self.data.cores.count) {
    if (draw) [self drawCores:NSMakeRect(LL_M, y, LL_W - 2 * LL_M, 46)];
    y += 54;
  }

  if (self.data.grid.count) {
    if (draw) {
      ll_heading(@"Connectivity history", y);
      [self drawGrid:NSMakeRect(LL_M, y + 22, cw, 28)];
    }
    y += 58;
  }

  if (draw) ll_heading(@"Details", y);
  y += 24;
  NSArray *details = self.data.details;
  if (self.data.bar && details.count) {
    y = [self rows:[details subarrayWithRange:NSMakeRange(0, 1)] at:y draw:draw] + 2;
    if (draw) [self drawBar:NSMakeRect(LL_M, y, LL_W - 2 * LL_M, 10)];
    y += 14;
    details = [details subarrayWithRange:NSMakeRange(1, details.count - 1)];
  }
  y = [self rows:details at:y draw:draw] + 5;
  NSUInteger at = 0;
  while (at < self.data.sections.count) {   /* a heading row, then its rows */
    NSUInteger end = at + 1;
    while (end < self.data.sections.count && ![self.data.sections[end][4] isEqual:@"heading"]) end++;
    if (draw) ll_heading(self.data.sections[at][0], y);
    y = [self rows:[self.data.sections subarrayWithRange:NSMakeRange(at + 1, end - at - 1)]
                at:y + 24 draw:draw] + 5;
    at = end;
  }
  if (self.data.loads.count) {
    if (draw) {
      ll_heading(@"Average load", y);
      CGFloat w = (LL_W - 2 * LL_M) / self.data.loads.count, x = LL_M + w / 2;
      for (NSArray *l in self.data.loads) {
        ll_text(l[0], x, y + 23, w, LL_CENTER, 10, NSFontWeightRegular, dim);
        ll_text(l[1], x, y + 36, w, LL_CENTER, 16, NSFontWeightSemibold, text);
        x += w;
      }
    }
    y += 66;
  }
  if (self.data.procs.count) {
    if (draw) {
      ll_heading(@"Top processes", y);
      ll_text(@"Process", 34, y + 24, 150, LL_LEFT, 11.5, NSFontWeightMedium, dim);
      BOOL two = [self.data.procs[0][5] length] > 0;   /* download and upload */
      const CGFloat x2 = LL_W - LL_M - 68;
      if (two) {
        [NSColor.systemBlueColor setFill];
        ll_round(NSMakeRect(x2 - 11, y + 27, 11, 11), 3);
        [NSColor.systemRedColor setFill];
        ll_round(NSMakeRect(LL_W - LL_M - 11, y + 27, 11, 11), 3);
      } else {
        ll_text(@"Usage", LL_W - LL_M, y + 24, 100, LL_RIGHT, 11.5, NSFontWeightMedium, dim);
      }
      CGFloat py = y + 46;
      for (NSArray *p in self.data.procs) {
        int pid = [p[3] intValue];   /* 0: a blank row */
        NSArray *look = pid ? ll_proc_look(pid, p[0]) : @[ p[0], [[NSImage new] autorelease] ];
        [(NSImage *)look[1] drawInRect:NSMakeRect(LL_M, py + 3, 14, 14) fromRect:NSZeroRect
                             operation:NSCompositingOperationSourceOver fraction:1
                        respectFlipped:YES hints:nil];
        ll_text(look[0], 34, py + 1, two ? 118 : 185, LL_LEFT, 12.5, NSFontWeightRegular, text);
        if (two) {
          ll_text(p[1], x2, py + 2, 66, LL_RIGHT, 11, NSFontWeightSemibold, text);
          ll_text(p[5], LL_W - LL_M, py + 2, 66, LL_RIGHT, 11, NSFontWeightSemibold, text);
        } else {
          ll_text(p[1], LL_W - LL_M, py + 1, 65, LL_RIGHT, 12.5, NSFontWeightSemibold, text);
        }
        py += LL_ROW;
      }
    }
    y += 46 + LL_ROW * self.data.procs.count;
  }
  return y + 8;
}

/* VoiceOver gets the drawn text as one description. */
- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityStaticTextRole; }
- (id)accessibilityValue {
  NSMutableString *s = [NSMutableString stringWithFormat:@"%@ %@. ", self.data.title, self.data.total];
  for (NSArray *row in self.data.speeds) [s appendFormat:@"%@: %@ %@. ", row[0], row[1], row[4]];
  for (NSArray *row in self.data.facts) [s appendFormat:@"%@: %@. ", row[0], row[1]];
  for (NSArray *row in self.data.details) [s appendFormat:@"%@ %@. ", row[0], row[1]];
  for (NSArray *row in self.data.sections) [s appendFormat:@"%@ %@. ", row[0], row[1]];
  for (NSArray *row in self.data.loads) [s appendFormat:@"Load, %@: %@. ", row[0], row[1]];
  for (NSArray *row in self.data.procs)
    if ([row[3] intValue]) [s appendFormat:[row[5] length] ? @"%@: download %@, upload %@. " : @"%@: %@. ",
                                                 ll_proc_look([row[3] intValue], row[0])[0], row[1], row[5]];
  return s;
}

- (void)showWindow:(id)sender {
  (void)sender;
  ll_panel_close();
  if (ll_on_window) ll_on_window();
}
- (void)showSettings:(id)sender {
  (void)sender;
  ll_panel_close();
  if (ll_on_settings) ll_on_settings();
}
@end

@implementation LLPanelWindow
- (BOOL)canBecomeKeyWindow { return YES; }   /* for Esc */
- (void)cancelOperation:(id)sender {
  (void)sender;
  ll_panel_close();
}
@end

static void ll_add_button(NSString *symbol, NSString *label, SEL action, CGFloat x) {
  NSButton *b = [NSButton buttonWithTitle:@"" target:ll_view action:action];
  if (@available(macOS 11.0, *))
    b.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:label];
  if (!b.image) b.title = label;
  b.imagePosition = b.image ? NSImageOnly : NSNoImage;
  b.bordered = NO;
  b.contentTintColor = NSColor.secondaryLabelColor;
  b.toolTip = label;
  b.accessibilityLabel = label;
  b.frame = NSMakeRect(x, 10, 24, 22);
  [ll_view addSubview:b];
}

static void ll_build_panel(void) {
  ll_panel = [[LLPanelWindow alloc]
      initWithContentRect:NSMakeRect(0, 0, LL_W, 100)
                styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                  backing:NSBackingStoreBuffered
                    defer:YES];
  ll_panel.level = NSPopUpMenuWindowLevel;
  ll_panel.opaque = NO;
  ll_panel.backgroundColor = NSColor.clearColor;
  ll_panel.hasShadow = YES;
  ll_panel.hidesOnDeactivate = NO;
  ll_panel.releasedWhenClosed = NO;
  ll_panel.excludedFromWindowsMenu = YES;
  ll_panel.collectionBehavior =
      NSWindowCollectionBehaviorMoveToActiveSpace | NSWindowCollectionBehaviorFullScreenAuxiliary;

  NSVisualEffectView *back = [[NSVisualEffectView new] autorelease];
  back.material = NSVisualEffectMaterialPopover;
  back.state = NSVisualEffectStateActive;
  const CGFloat r = 12;
  NSImage *mask = [NSImage imageWithSize:NSMakeSize(2 * r + 1, 2 * r + 1) flipped:NO
                          drawingHandler:^BOOL(NSRect b) {
    [NSColor.blackColor setFill];
    ll_round(b, r);
    return YES;
  }];
  mask.capInsets = NSEdgeInsetsMake(r, r, r, r);
  mask.resizingMode = NSImageResizingModeStretch;
  back.maskImage = mask;   /* the material and the shadow */
  back.wantsLayer = YES;   /* the views on top of it */
  back.layer.cornerRadius = r;
  back.layer.masksToBounds = YES;
  ll_panel.contentView = back;

  /* Scrolls only on screens too short for the whole panel. */
  ll_scroll = [[NSScrollView alloc] initWithFrame:back.bounds];
  ll_scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  ll_scroll.drawsBackground = NO;
  ll_scroll.hasVerticalScroller = YES;
  ll_scroll.autohidesScrollers = YES;
  ll_scroll.scrollerStyle = NSScrollerStyleOverlay;
  ll_scroll.verticalScrollElasticity = NSScrollElasticityNone;
  ll_scroll.automaticallyAdjustsContentInsets = NO;
  ll_scroll.documentView = ll_view;
  [back addSubview:ll_scroll];
  ll_add_button(@"chart.bar.fill", @"Open Loadline", @selector(showWindow:), 8);
  ll_add_button(@"gearshape", @"Settings", @selector(showSettings:), LL_W - 32);
}

/* Fits the panel to its contents, hanging from the menu bar under the anchor. */
static void ll_place(void) {
  NSScreen *screen = NSScreen.mainScreen;
  for (NSScreen *s in NSScreen.screens)
    if (NSPointInRect(NSMakePoint(NSMidX(ll_anchor), NSMidY(ll_anchor)), s.frame)) screen = s;
  NSRect vis = screen.visibleFrame;
  CGFloat full = [ll_view layout:NO], top = NSMinY(ll_anchor) - 4;
  CGFloat h = MIN(full, top - NSMinY(vis) - 8);
  CGFloat x = MAX(NSMinX(vis) + 8, MIN(NSMidX(ll_anchor) - LL_W / 2, NSMaxX(vis) - LL_W - 8));
  NSRect frame = NSMakeRect(round(x), round(top - h), LL_W, h);
  if (!NSEqualRects(frame, ll_panel.frame)) {
    [ll_panel setFrame:frame display:YES];
    [ll_panel invalidateShadow];
  }
  if (ll_view.frame.size.height != full) [ll_view setFrameSize:NSMakeSize(LL_W, full)];
}

int ll_panel_open_kind(void) { return atomic_load(&ll_open_kind); }

void ll_panel_close(void) {
  if (!ll_panel.visible) return;
  atomic_store(&ll_open_kind, -1);
  [ll_panel orderOut:nil];
  for (id m in ll_monitors) [NSEvent removeMonitor:m];
  [ll_monitors removeAllObjects];
  for (id o in ll_observers) [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:o];
  [ll_observers removeAllObjects];
}

void ll_panel_toggle(int kind, NSRect anchor, void (^on_window)(void), void (^on_settings)(void)) {
  BOOL same = ll_panel.visible && ll_shown == kind;
  ll_panel_close();
  if (same || !ll_data[kind]) return;   /* no data before the first sample */
  if (!ll_view) ll_view = [[LLPanelView alloc] initWithFrame:NSMakeRect(0, 0, LL_W, 100)];
  if (!ll_panel) ll_build_panel();
  if (!ll_monitors) ll_monitors = [NSMutableArray new], ll_observers = [NSMutableArray new];
  [ll_on_window release], [ll_on_settings release];
  ll_on_window = [on_window copy];
  ll_on_settings = [on_settings copy];
  ll_anchor = anchor;
  ll_shown = kind;
  ll_view.data = ll_data[kind];
  ll_panel.title = ll_view.data.title;
  ll_place();
  [ll_view scrollPoint:NSZeroPoint];
  ll_view.needsDisplay = YES;
  [ll_panel makeKeyAndOrderFront:nil];
  atomic_store(&ll_open_kind, kind);

  NSEventMask clicks = NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown;
  /* Clicks in other apps, then in our own windows. The status item's window is
   * left to its button, which toggles the panel or opens the menu. */
  id global = [NSEvent addGlobalMonitorForEventsMatchingMask:clicks handler:^(NSEvent *e) {
    (void)e;
    /* macOS 27 reports clicks on the status item here as well; closing now
     * would make the button open the panel again. */
    if (!NSMouseInRect(NSEvent.mouseLocation, ll_anchor, NO)) ll_panel_close();
  }];
  id local = [NSEvent addLocalMonitorForEventsMatchingMask:clicks handler:^NSEvent *(NSEvent *e) {
    if (e.window != ll_panel && e.window.level != NSStatusWindowLevel) ll_panel_close();
    return e;
  }];
  if (global) [ll_monitors addObject:global];
  if (local) [ll_monitors addObject:local];
  for (NSNotificationName name in @[ NSWorkspaceDidActivateApplicationNotification,
                                     NSWorkspaceActiveSpaceDidChangeNotification ])
    [ll_observers addObject:[NSWorkspace.sharedWorkspace.notificationCenter
                                addObserverForName:name object:nil queue:nil
                                        usingBlock:^(NSNotification *n) {
                                          NSRunningApplication *app =
                                              n.userInfo[NSWorkspaceApplicationKey];
                                          if (![app isEqual:NSRunningApplication.currentApplication])
                                            ll_panel_close();
                                        }]];
}

static NSString *ll_str(const char *s) {
  NSString *r = s ? [NSString stringWithUTF8String:s] : nil;
  return r ? r : @"";   /* nil for a process name that isn't valid UTF-8 */
}

static NSArray *ll_rows(const ll_panel_row *rows, int n) {
  NSMutableArray *a = [NSMutableArray arrayWithCapacity:(NSUInteger)n];
  for (int i = 0; i < n; i++)
    [a addObject:@[ ll_str(rows[i].label), ll_str(rows[i].value), @(rows[i].color), @(rows[i].pid),
                     ll_str(rows[i].symbol), ll_str(rows[i].value2) ]];
  return a;
}

static NSArray *ll_numbers(const double *v, int n) {
  NSMutableArray *a = [NSMutableArray arrayWithCapacity:(NSUInteger)n];
  for (int i = 0; i < n; i++) [a addObject:@(v[i])];
  return a;
}

static NSArray *ll_parts(const ll_panel_part *parts, int n) {
  NSMutableArray *a = [NSMutableArray arrayWithCapacity:(NSUInteger)n];
  for (int i = 0; i < n; i++) [a addObject:@[ @(parts[i].percent), @(parts[i].color) ]];
  return a;
}

void ll_panel_update(int kind, const ll_panel_data *p) {
  if (!ll_data[kind]) ll_data[kind] = [LLPanelData new];
  LLPanelData *d = ll_data[kind];
  d.title = ll_str(p->title);
  d.total = ll_str(p->total);
  d.history = ll_numbers(p->history, p->nhistory);
  d.up = ll_numbers(p->up, p->nup);
  d.down = ll_numbers(p->down, p->ndown);
  d.upPeak = ll_str(p->up_peak);
  d.downPeak = ll_str(p->down_peak);
  d.maxHistory = p->max_history;
  d.bar = p->bar != 0;
  d.parts = ll_parts(p->parts, p->nparts);
  d.cores = ll_parts(p->cores, p->ncores);
  d.facts = ll_rows(p->facts, p->nfacts);
  d.details = ll_rows(p->details, p->ndetails);
  d.sections = ll_rows(p->sections, p->nsections);
  d.speeds = ll_rows(p->speeds, p->nspeeds);
  d.grid = ll_parts(p->grid, p->ngrid);
  d.loads = ll_rows(p->loads, p->nloads);
  d.procs = ll_rows(p->procs, p->nprocs);
  if (ll_panel.visible && ll_shown == kind) {
    ll_place();
    ll_view.needsDisplay = YES;
  }
}
