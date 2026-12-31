## The few things that Nim 2 and Nimony (the compiler for Nim 3) spell
## differently, so that the app builds with both.

when defined(nimony):
  {.feature: "lenientnils".}
else:
  template toCString*(s: var string): cstring =
    ## Nimony's strings have no terminating zero until this adds one.
    s.cstring

when defined(nimony):
  type CatchableError* = ErrorCode
  proc errorText*(e: ErrorCode): string = (if e == ValueError: "invalid value" else: $e)
else:
  proc errorText*(e: ref CatchableError): string = e.msg

template raiseError*(kind: untyped; message: string) =
  ## Nimony's exceptions are plain error codes, without a message.
  when defined(nimony): raise kind
  else: raise newException(kind, message)

proc toShared*[T](x: sink T): ptr T =
  ## Moves `x` to memory that any thread can take it out of.
  when defined(nimony): result = cast[ptr T](alloc0(sizeof(T)))
  else: result = createShared(T)
  result[] = x

when defined(nimony):
  proc fromShared*[T](p: ptr T): T {.nodestroy.} =
    ## Takes a value out again and frees the memory.
    result = p[]
    dealloc(p)
else:
  proc fromShared*[T](p: ptr T): T =
    result = move(p[])
    deallocShared(p)

proc textAt*(p: pointer): string =
  ## Copies the zero-terminated text at `p`, such as a buffer that C filled in.
  if p == nil: "" else: $cast[cstring](p)

when defined(nimony):
  import std/times

  proc epochTime*(): float =
    ## Seconds since the Unix epoch, as in Nim 2's std/times.
    let t = getTime()
    t.toUnix.float + t.nanosecond.float / 1e9

  const NimVersion* = "3 (Nimony)"   # it has no version constant

  proc max*(xs: openArray[float]): float =
    result = xs[0]
    for x in xs: result = max(result, x)

  proc add*[T](s: var seq[T]; items: seq[T]) =
    for x in items: s.add x
