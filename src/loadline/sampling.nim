## Background sampling: a worker thread takes a snapshot every interval and
## hands it to the UI thread, so a slow read (thousands of processes, a
## sleepy GPU driver) never blocks the window, and samples keep coming while
## the window is hidden (menu bar mode).
##
## Snapshots cross threads by ownership transfer: the worker moves each one
## into shared memory and `webview_dispatch` runs `deliver` on the UI thread,
## which moves it out again. Nothing is shared or copied, so no locks are
## needed; the settings the UI changes are atomics.

when defined(nimony):
  {.feature: "v2".}

import std/[monotimes, os, times]
when defined(nimony): import nimony_threads
else: import std/[atomics, typedthreads]
import compat, sysinfo, webview

type SnapshotHandler* = proc (snap: sink Snapshot) {.nimcall.}
  ## Runs on the UI thread for every snapshot.

const firstDelay = initDuration(milliseconds = 300)   # after priming the counters

var
  worker: Thread[Webview]
  intervalMs: Atomic[int]
  paused, stopping: Atomic[bool]
  handler: SnapshotHandler   # read on the UI thread only

proc deliver(w: Webview; arg: pointer) {.cdecl.} =
  var snap = fromShared(cast[ptr Snapshot](arg))
  if handler != nil: handler(move(snap))

proc sampleLoop(w: Webview) {.nimcall, gcsafe.} =
  var s = Sampler()
  var wasPaused = true          # prime the counters before the first sample
  var next, last = MonoTime()
  while not stopping.load(moRelaxed):
    if paused.load(moRelaxed):
      wasPaused = true
      sleep 50
      continue
    if wasPaused:
      # Rates after a pause would average over the whole pause: start fresh.
      wasPaused = false
      discard s.sample()
      last = getMonoTime()
      next = last + firstDelay
    let now = getMonoTime()
    # Re-read every pass, so a new interval applies to the sample in progress.
    next = min(next, last + initDuration(milliseconds = intervalMs.load(moRelaxed)))
    if now < next:
      sleep max(1, min(25, (next - now).inMilliseconds.int))
      continue
    # Every process, not just the busiest: the page filters, sorts and
    # builds the process tree from the full list.
    var snap = s.sample(topN = high(int))
    last = now
    next = now + initDuration(milliseconds = intervalMs.load(moRelaxed))
    w.dispatch(deliver, toShared(move(snap)))

proc configureSampler*(interval: int; isPaused: bool) =
  ## Safe to call at any time from the UI thread.
  intervalMs.store(clamp(interval, 250, 60_000), moRelaxed)
  paused.store(isPaused, moRelaxed)

proc startSampler*(w: Webview; onSnapshot: SnapshotHandler; interval = 1000) =
  handler = onSnapshot
  configureSampler(interval, paused.load(moRelaxed))
  stopping.store(false)
  createThread(worker, sampleLoop, w)

proc stopSampler*() =
  ## Stops and joins the worker. Call before destroying the web view.
  stopping.store(true)
  joinThread(worker)
