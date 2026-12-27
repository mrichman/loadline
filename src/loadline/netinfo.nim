## Connectivity, addresses and per-process traffic for the Network panel of the
## macOS menu bar, gathered on a thread of their own because all of it can block.
##
## Every `probeEvery` seconds it measures latency. The rest only runs while the
## panel is open: the interface, traffic per process (from `nettop`, which may
## see every process) and the public address. Nothing runs at all while the
## Network reading is switched off. See `platform/c/macos_net.m` for what goes
## out to the internet.

import std/[strutils, tables]
import types

const
  netHistory* = 90       ## latency checks kept
  probeEvery* = 5        ## seconds between them

proc parseNettop*(text: string): Table[int, NetProc] =
  ## Cumulative bytes by PID, from lines like "Google Chrome H.4344,123,456,".
  for line in text.splitLines:
    let f = line.split(',')
    if f.len < 3: continue
    let dot = f[0].rfind('.')
    if dot < 1: continue
    try:
      let pid = parseInt(f[0][dot + 1 .. ^1])
      result[pid] = NetProc(pid: pid, name: f[0][0 ..< dot],
                            rxTotal: parseBiggestUInt(f[1]), txTotal: parseBiggestUInt(f[2]))
    except ValueError: discard   # the header

proc jitter*(ms: openArray[float]): float =
  ## Mean change from one check to the next, over those that got an answer.
  var prev = -1.0
  var n = 0
  for x in ms:
    if x < 0: continue
    if prev >= 0:
      result += abs(x - prev)
      inc n
    prev = x
  if n > 0: result /= n.float else: result = -1

when defined(macosx):
  import std/[algorithm, atomics, locks, monotimes, os, osproc, streams, times, typedthreads]

  {.compile: "platform/c/macos_net.m".}
  {.passL: "-framework Foundation -framework SystemConfiguration".}

  type CNetIf {.bycopy.} = object   # ll_net_if
    bsd: array[16, char]
    name: array[128, char]
    mac: array[32, char]
    ip: array[64, char]
    up: cint

  proc ll_net_interface(o: ptr CNetIf): cint {.importc, cdecl.}
  proc ll_net_latency(): cdouble {.importc, cdecl.}
  proc ll_net_public(ip, country: pointer) {.importc, cdecl.}

  var
    worker: Thread[proc (): bool {.nimcall, gcsafe.}]
    active, stopping, stopped: Atomic[bool]
    lock: Lock
    shared: NetInfo      # guarded by `lock`

  proc str(a: openArray[char]): string = $cast[cstring](unsafeAddr a[0])

  proc nettop(): Table[int, NetProc] =
    # -n matters: without it nettop spends seconds on reverse DNS lookups.
    try:
      let p = startProcess("/usr/bin/nettop", options = {}, args = [
        "-P", "-L", "1", "-n", "-x", "-t", "external", "-J", "bytes_in,bytes_out"])
      defer: p.close()
      result = parseNettop(p.outputStream.readAll())
      discard p.waitForExit()
    except CatchableError: discard

  proc run(isOpen: proc (): bool {.nimcall, gcsafe.}) {.thread.} =
    var
      info: NetInfo
      nextProbe, nextDetails, nextPublic, trafficAt: MonoTime
      traffic: Table[int, NetProc]
      publicFor = ""     # interface and local address the public one belongs to
    template publish() =
      withLock lock:
        {.cast(gcsafe).}: shared = info
    template seconds(n: int): Duration = initDuration(seconds = n)
    while not stopping.load(moRelaxed):
      if not active.load(moRelaxed):
        sleep 100
        continue

      if getMonoTime() >= nextProbe:
        nextProbe = getMonoTime() + seconds(probeEvery)
        if info.checks.len >= netHistory: info.checks.delete(0)
        info.checks.add ll_net_latency()
        publish()

      if not isOpen():
        traffic.clear()
        nextDetails = MonoTime()
        sleep 100
        continue

      if getMonoTime() >= nextDetails:
        nextDetails = getMonoTime() + seconds(1)
        var c: CNetIf
        discard ll_net_interface(addr c)
        (info.bsdName, info.interfaceName, info.mac, info.localIp, info.up) =
          (str(c.bsd), str(c.name), str(c.mac), str(c.ip), c.up != 0)

        let now = getMonoTime()
        let cur = nettop()
        let secs = (now - trafficAt).inMilliseconds.float / 1000
        info.procs.setLen 0
        for pid, p in cur:
          var x = p
          if pid in traffic and secs > 0:
            let old = traffic[pid]
            # Totals drop when a connection's record goes away.
            if x.rxTotal > old.rxTotal: x.rxRate = float(x.rxTotal - old.rxTotal) / secs
            if x.txTotal > old.txTotal: x.txRate = float(x.txTotal - old.txTotal) / secs
          info.procs.add x
        info.procs.sort(proc (a, b: NetProc): int =
          result = cmp(b.rxRate + b.txRate, a.rxRate + a.txRate)
          if result == 0: result = cmp(b.rxTotal + b.txTotal, a.rxTotal + a.txTotal))
        if info.procs.len > 8: info.procs.setLen 8
        (traffic, trafficAt) = (cur, now)
        publish()

        let network = info.bsdName & " " & info.localIp
        if network != publicFor or getMonoTime() >= nextPublic:
          if network != publicFor:
            info.publicIps.setLen 0
            info.publicChecked = false
            publish()
          var ip: array[2, array[64, char]]
          var country: array[2, array[8, char]]
          ll_net_public(addr ip, addr country)
          info.publicIps.setLen 0
          for i in 0 .. 1:
            if ip[i][0] != '\0':
              info.publicIps.add PublicIp(address: str(ip[i]), country: str(country[i]))
          info.publicChecked = true
          publicFor = network
          # Rarely changes; try again sooner when it couldn't be found.
          nextPublic = getMonoTime() + seconds(if info.publicIps.len > 0: 300 else: 15)
          publish()
      sleep 100
    stopped.store(true)

  proc startNetProbe*(isOpen: proc (): bool {.nimcall, gcsafe.}) =
    ## `isOpen`: is the Network panel showing? Called from the probe thread.
    initLock lock
    createThread(worker, run, isOpen)

  proc setNetProbe*(on: bool) = active.store(on, moRelaxed)

  proc currentNetInfo*(): NetInfo =
    withLock lock: result = shared

  proc stopNetProbe*() =
    ## Waits briefly; a request in flight may take seconds and isn't worth
    ## holding up the exit for.
    stopping.store(true)
    for _ in 0 ..< 30:
      if stopped.load: return
      sleep 10
else:
  proc startNetProbe*(isOpen: proc (): bool {.nimcall, gcsafe.}) = discard
  proc setNetProbe*(on: bool) = discard
  proc currentNetInfo*(): NetInfo = discard
  proc stopNetProbe*() = discard
