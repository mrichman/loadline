## `loadline --tui`: a terminal dashboard. tuiview.nim draws the frames; this
## module owns the terminal: alternate screen, key input without Enter,
## resizes, and putting everything back on exit (including Ctrl-C).
##
## Sampling happens here on the main thread: a terminal app has no UI thread
## to keep free, so the loop is just sample, draw, wait for a key or the next
## tick. Plain ANSI escape codes, no curses library; Windows 10 and later
## understand them once virtual terminal processing is switched on.

when defined(nimony):
  {.feature: "v2".}
  import std/syncio

import std/[monotimes, os, terminal, times]
import sysinfo, tuiview

when defined(windows):
  proc kbhit(): cint {.importc: "_kbhit", header: "<conio.h>".}
  proc getch(): cint {.importc: "_getch", header: "<conio.h>".}
  proc GetStdHandle(n: int32): pointer {.stdcall, dynlib: "kernel32", importc.}
  proc GetConsoleMode(h: pointer; mode: ptr uint32): int32 {.stdcall, dynlib: "kernel32", importc.}
  proc SetConsoleMode(h: pointer; mode: uint32): int32 {.stdcall, dynlib: "kernel32", importc.}
  proc SetConsoleOutputCP(cp: uint32): int32 {.stdcall, dynlib: "kernel32", importc.}
  const
    STD_OUTPUT_HANDLE = -11'i32
    ENABLE_VIRTUAL_TERMINAL_PROCESSING = 0x0004'u32
  var savedOutMode: uint32
else:
  when defined(nimony): import platform/nimony_posix as posix
  else: import std/[posix, termios]
  var savedTermios = default(Termios)

const intervals = [500, 1000, 2000, 5000]

var active = false

proc enterTerminal() =
  when defined(windows):
    let h = GetStdHandle(STD_OUTPUT_HANDLE)
    discard GetConsoleMode(h, addr savedOutMode)
    discard SetConsoleMode(h, savedOutMode or ENABLE_VIRTUAL_TERMINAL_PROCESSING)
    discard SetConsoleOutputCP(65001)   # UTF-8 for the bars and arrows
  else:
    discard tcGetAttr(STDIN_FILENO, addr savedTermios)
    var raw = savedTermios
    # No line buffering or echo; signals (Ctrl-C) still work.
    raw.c_lflag = raw.c_lflag and not Cflag(ICANON or ECHO)
    raw.c_cc[VMIN] = 0.char
    raw.c_cc[VTIME] = 0.char
    discard tcSetAttr(STDIN_FILENO, TCSAFLUSH, addr raw)
  # Alternate screen (the shell's screen comes back on exit), hidden cursor.
  stdout.write "\e[?1049h\e[?25l"
  stdout.flushFile
  active = true

proc leaveTerminal() {.noconv.} =
  if not active: return
  active = false
  stdout.write "\e[0m\e[?25h\e[?1049l"
  stdout.flushFile
  when defined(windows):
    discard SetConsoleMode(GetStdHandle(STD_OUTPUT_HANDLE), savedOutMode)
  else:
    discard tcSetAttr(STDIN_FILENO, TCSAFLUSH, addr savedTermios)

proc onCtrlC() {.noconv.} =
  leaveTerminal()
  quit 0

proc readKey(timeoutMs: int): string =
  ## Waits up to `timeoutMs` for input and returns what arrived ("" if none).
  ## An escape sequence (arrow keys etc.) comes back whole.
  when defined(windows):
    let deadline = getMonoTime() + initDuration(milliseconds = timeoutMs)
    while kbhit() == 0:
      if getMonoTime() >= deadline: return ""
      sleep 15
    while kbhit() != 0: result.add char(getch())
  else:
    result = ""
    var fds {.noinit.}: TFdSet
    FD_ZERO(fds)
    FD_SET(STDIN_FILENO, fds)
    var tv = Timeval(tv_sec: posix.Time(timeoutMs div 1000),
                     tv_usec: Suseconds((timeoutMs mod 1000) * 1000))
    if select(STDIN_FILENO + 1, addr fds, nil, nil, addr tv) <= 0: return ""
    var buf {.noinit.}: array[32, char]
    let n = read(STDIN_FILENO, addr buf[0], buf.len)
    for i in 0 ..< max(0, n): result.add buf[i]

proc draw(st: TuiState; color: bool) =
  let (w, h) = (terminalWidth(), terminalHeight())
  var outp = "\e[?2026h\e[H"   # synchronized update (where supported), cursor home
  let lines = st.frame(w, h, color)
  for i, l in lines:
    outp.add l & "\e[K"
    if i < lines.high: outp.add "\r\n"
  outp.add "\e[J\e[?2026l"     # clear whatever is left below
  stdout.write outp
  stdout.flushFile

proc runTui*(appName, version: string; intervalMs: int; fahrenheit: bool) =
  if not isatty(stdout) or not isatty(stdin):
    stderr.writeLine "--tui needs an interactive terminal"
    quit 1
  var st = TuiState(appName: appName, version: version, info: readSystemInfo(),
                    intervalMs: intervalMs, fahrenheit: fahrenheit)
  let color = getEnv("NO_COLOR").len == 0
  var sampler = Sampler()
  discard sampler.sample(topN = 0)   # primes the counters

  enterTerminal()
  setControlCHook(onCtrlC)
  defer: leaveTerminal()

  var next = getMonoTime() + initDuration(milliseconds = 300)
  var size = (terminalWidth(), terminalHeight())
  var dirty = true
  while true:
    let now = getMonoTime()
    if not st.paused and now >= next:
      st.snap = sampler.sample(topN = 200)
      st.ready = true
      st.pushHistory()
      next = now + initDuration(milliseconds = st.intervalMs)
      dirty = true
    let newSize = (terminalWidth(), terminalHeight())
    if newSize != size:
      size = newSize
      dirty = true
    if dirty:
      st.draw(color)
      dirty = false

    # Wake for a key, the next sample, or every 100 ms to notice resizes.
    let untilNext = (next - getMonoTime()).inMilliseconds.int
    let input = readKey(clamp(untilNext, 1, 100))
    if input == "\e": break               # Esc on its own; longer means a key sequence
    if input.len == 0 or input[0] == '\e': continue
    for key in input:                     # keys typed quickly arrive together
      dirty = true
      case key
      of 'q', 'Q': return
      of ' ':
        st.paused = not st.paused
        if not st.paused:
          # The first sample after a pause would average over the whole pause.
          discard sampler.sample(topN = 0)
          next = getMonoTime() + initDuration(milliseconds = 300)
      of '+', '=':
        st.intervalMs = intervals[min(intervals.find(st.intervalMs) + 1, intervals.high)]
        next = getMonoTime() + initDuration(milliseconds = st.intervalMs)
      of '-', '_':
        st.intervalMs = intervals[max(intervals.find(st.intervalMs) - 1, 0)]
        next = getMonoTime() + initDuration(milliseconds = st.intervalMs)
      of 's', 'S': st.sortByMem = not st.sortByMem
      of 't', 'T': st.fahrenheit = not st.fahrenheit
      else: discard
