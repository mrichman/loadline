/* macOS: the panel with details that opens under the CPU, RAM, SSD or network
 * reading in the menu bar. The structs match CPanel* in tray.nim, the enums those in
 * panel.nim. */
#ifndef LL_PANEL_H
#define LL_PANEL_H

enum { LL_PANEL_CPU, LL_PANEL_RAM, LL_PANEL_DISK, LL_PANEL_NET, LL_PANEL_COUNT };
enum { LL_PC_NONE, LL_PC_RED, LL_PC_BLUE, LL_PC_GRAY, LL_PC_TEAL, LL_PC_INDIGO, LL_PC_ORANGE,
       LL_PC_PINK, LL_PC_GREEN };

typedef struct {
  const char *label, *value;
  const char *value2; /* second column, processes only */
  const char *symbol; /* facts: SF Symbol; speeds: the unit; sections: "heading" for a title */
  int color, pid;
} ll_panel_row;

typedef struct {
  double percent;
  int color;
} ll_panel_part;

typedef struct {
  const char *title, *total;
  const double *history;         /* %, oldest first */
  const double *up, *down;       /* two rates in % of their peaks, instead of history */
  const char *up_peak, *down_peak;
  const ll_panel_part *parts;    /* the ring, clockwise from the top */
  const ll_panel_part *cores;
  const ll_panel_part *grid;     /* connectivity checks, colors only */
  const ll_panel_row *speeds;    /* in place of the ring */
  const ll_panel_row *facts;     /* beside the ring */
  const ll_panel_row *details, *sections, *loads, *procs;
  int nhistory, nup, ndown, max_history, nparts, ncores, ngrid, nspeeds, nfacts, ndetails, nsections,
       nloads, nprocs;
  int bar;                       /* draw the parts as a bar under the first detail too */
} ll_panel_data;

/* The kind of the open panel, or -1. Safe from any thread. */
int ll_panel_open_kind(void);

/* Copies everything it needs; redraws the panel when it is open. */
void ll_panel_update(int kind, const ll_panel_data *p);

#ifdef __OBJC__
#import <Cocoa/Cocoa.h>
/* anchor: the reading, in screen coordinates. Opens its panel under it, or
 * closes it when open. The callbacks run for the buttons in the header. */
void ll_panel_toggle(int kind, NSRect anchor, void (*on_window)(void), void (*on_settings)(void));
void ll_panel_close(void);
#endif

#endif
