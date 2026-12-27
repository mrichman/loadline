## Parsers for Linux's /proc/<pid> files. Pure, so the tests can feed them
## anything on any OS.

import std/[options, strutils]

type ProcStat* = object
  name*: string          ## cut at 15 bytes by the kernel
  ppid*, threads*: int
  ticks*, startTicks*: uint64   ## CPU time used; start time since boot
  rssPages*: uint64

proc parseStat*(stat: string): Option[ProcStat] =
  ## /proc/<pid>/stat. The name is in parentheses and may itself contain ") ".
  let open = stat.find('(')
  let close = stat.rfind(')')
  if open < 0 or close < open: return
  let f = stat.substr(close + 1).splitWhitespace   # f[0] is field 3 (state)
  if f.len < 22: return
  try:
    result = some ProcStat(name: stat[open + 1 ..< close], ppid: parseInt(f[1]),
                           threads: parseInt(f[17]),
                           ticks: parseBiggestUInt(f[11]) + parseBiggestUInt(f[12]),
                           startTicks: parseBiggestUInt(f[19]), rssPages: parseBiggestUInt(f[21]))
  except ValueError: discard

proc parseIo*(io: string): Option[tuple[read, written: uint64]] =
  ## /proc/<pid>/io: bytes that reached the storage layer.
  var r: tuple[read, written: uint64]
  var found = false
  for line in io.splitLines:
    try:
      if line.startsWith("read_bytes: "):
        r.read = parseBiggestUInt(line.substr(12))
        found = true
      elif line.startsWith("write_bytes: "): r.written = parseBiggestUInt(line.substr(13))
    except ValueError: discard
  if found: result = some r

proc fieldAfter*(text, label: string): string =
  ## The first word after a line's label: ("Uid:\t1000\t1000", "Uid:") -> "1000".
  for line in text.splitLines:
    if line.startsWith(label):
      let words = line.substr(label.len).splitWhitespace
      return if words.len > 0: words[0] else: ""
