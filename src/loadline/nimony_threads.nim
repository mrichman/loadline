## What the window's threads use from Nim 2's std/atomics, std/typedthreads,
## under the same names, for Nimony, whose standard library doesn't
## have it.

{.feature: "v2".}

import std/[atomics, locks, rawthreads, syncio]
export locks
from std/atomics import MemoryOrder, moRelaxed, moSequentiallyConsistent
export MemoryOrder

# ------------------------------------------------------------------ atomics

type Atomic*[T] = object
  value: T

proc load*[T](a: var Atomic[T]; order = moSequentiallyConsistent): T = atomicLoad(a.value, order)
proc store*[T](a: var Atomic[T]; value: T; order = moSequentiallyConsistent) =
  atomicStore(a.value, value, order)

# ------------------------------------------------------------------ threads

type
  Thread*[T] = object
    ## Must stay where it is while the thread runs.
    raw: RawThread
    run: proc (arg: T) {.nimcall.}
    arg: T

proc main[T](thread: pointer) {.nimcall.} =
  let t = cast[ptr Thread[T]](thread)
  let run = t.run
  run(t.arg)

proc createThread*[T](t: var Thread[T]; run: proc (arg: T) {.nimcall.}; arg: T) =
  t.run = run
  t.arg = arg
  try: create(t.raw, main[T], addr t)
  except: quit "can't start a thread"

proc joinThread*[T](t: var Thread[T]) = join(t.raw)
