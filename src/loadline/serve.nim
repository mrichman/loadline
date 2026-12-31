## `loadline --serve`: an HTTP endpoint for Prometheus (and anything else
## that speaks HTTP), with no window.
##
##   GET /metrics        Prometheus text format (see metrics.nim)
##   GET /api/snapshot   the same JSON as `--dump`
##   GET /               a short index
##
## Samples are taken on a timer, not per request, so the rates cover a fixed
## interval and several scrapers don't skew each other's numbers.

when defined(nimony):
  {.feature: "v2".}
  import std/syncio
  import platform/nimony_posix, nimony_json
  type Port* = distinct uint16
  {.pragma: mayRaise, raises.}
else:
  {.pragma: mayRaise.}
  import std/[asyncdispatch, asynchttpserver, json, jsonutils]

import std/[monotimes, strutils, times]
import compat, sysinfo, metrics

type
  ServeState = (when defined(nimony): State else: ref State)
  State = object
    info: SystemInfo
    sampler: Sampler
    latest: Snapshot
    sampleSeconds: float
    version: string

proc parseAddress*(spec: string): tuple[host: string; port: Port] {.mayRaise.} =
  ## "" -> 127.0.0.1:9100, "9200" -> 127.0.0.1:9200, "0.0.0.0:9100" as given.
  ## Loopback by default: exposing the metrics to the network is opt-in.
  result = ("127.0.0.1", Port(9100))
  if spec.len == 0: return
  let colon = spec.rfind(':')
  let portText = if colon < 0: spec else: spec[colon + 1 .. ^1]
  if colon > 0: result.host = spec[0 ..< colon].strip(chars = {'[', ']'})
  let port = parseInt(portText)
  if port notin 1 .. 65535: raiseError(ValueError, "port out of range: " & portText)
  result.port = Port(port)

proc takeSample(st: var ServeState) =
  let t0 = getMonoTime()
  st.latest = st.sampler.sample(topN = 10)
  st.sampleSeconds = (getMonoTime() - t0).inNanoseconds.float / 1e9

proc index(st: ServeState): string =
  "Loadline " & st.version & " on " & st.info.hostname & "\n\n" &
  "/metrics        Prometheus metrics\n" &
  "/api/snapshot   latest sample as JSON\n"

proc greet(host: string; port: Port; intervalMs: int; version: string) =
  let shown = if ':' in host: "[" & host & "]" else: host
  echo "Loadline ", version, ": serving http://", shown, ":", port.int, "/metrics",
       " (sampling every ", intervalMs, " ms; Ctrl-C to stop)"
  when defined(nimony): stdout.flushFile   # as Nim 2's `echo` does

when defined(nimony):
  # It has no asynchronous HTTP server. This one takes one request at a time,
  # and samples between them.
  proc snapshotJson(st: ServeState): string =
    var t = createJsonTree()
    t.buildObject:
      t.addMember("system", st.info)
      t.addMember("sample", st.latest)
    $t

  proc request(client: cint): string =
    ## The first line, such as "GET /metrics HTTP/1.1"; "" if none came in time.
    result = ""
    let start = getMonoTime()
    var buf {.noinit.}: array[4096, char]
    while "\r\n\r\n" notin result:
      if result.len > 16384 or (getMonoTime() - start).inMilliseconds > 2000: return ""
      let n = client.receive(addr buf[0], sizeof(buf))
      if n <= 0: return ""
      for i in 0 ..< n: result.add buf[i]
    result = result[0 ..< result.find('\r')]

  proc answer(st: ServeState; client: cint) =
    let line = client.request.split(' ')
    if line.len != 3: return
    var (status, kind, body) = ("200 OK", "text/plain; charset=utf-8", "")
    let path = line[1].split('?')[0]
    if line[0] != "GET" and line[0] != "HEAD":
      status = "405 Method Not Allowed\r\nAllow: GET, HEAD"
      body = "Method not allowed\n"
    elif path == "/metrics":
      kind = "text/plain; version=0.0.4; charset=utf-8"
      body = prometheusText(st.info, st.latest, st.version, st.sampleSeconds)
    elif path == "/api/snapshot":
      kind = "application/json"
      body = st.snapshotJson
    elif path == "/": body = index(st)
    else:
      status = "404 Not Found"
      body = "Not found\n"
    client.sendAll("HTTP/1.1 " & status & "\r\nContent-Type: " & kind & "\r\nContent-Length: " &
                   $body.len & "\r\nConnection: close\r\n\r\n" & (if line[0] == "HEAD": "" else: body))

  proc serve*(spec: string; intervalMs: int; version: string) {.raises.} =
    let (host, port) = parseAddress(spec)
    let server = listenOn(if host == "localhost": "127.0.0.1" else: host, port.int)
    if server < 0:
      let reason = if errno != 0: textAt(strerror(errno)) else: "not a numeric address"
      stderr.writeLine "--serve: can't listen on " & host & ": " & reason
      quit 1
    var st = State(info: readSystemInfo(), version: version, sampler: Sampler())
    discard st.sampler.sample()   # primes the counters; rates start with the next one
    let interval = initDuration(milliseconds = intervalMs)
    var next = getMonoTime() + initDuration(milliseconds = 300)
    greet(host, port, intervalMs, version)
    while true:
      let left = (next - getMonoTime()).inMilliseconds.int
      if left <= 0:
        st.takeSample()
        next = getMonoTime() + interval
      else:
        let client = server.acceptWithin(left)
        if client >= 0:
          st.answer(client)
          discard close(client)

else:
  proc sampleLoop(st: ServeState; intervalMs: int) {.async.} =
    var st = st
    while true:
      await sleepAsync(intervalMs)
      st.takeSample()

  proc snapshotJson(st: ServeState): string =
    let opts = ToJsonOptions(enumMode: joptEnumString, jsonNodeMode: joptJsonNodeAsRef)
    $(%*{"system": st.info.toJson(opts), "sample": st.latest.toJson(opts)})

  proc serve*(spec: string; intervalMs: int; version: string) =
    let (host, port) = parseAddress(spec)
    var st = ServeState(info: readSystemInfo(), version: version)
    discard st.sampler.sample()   # primes the counters; rates start with the next one
    waitFor sleepAsync(300)
    st.takeSample()

    proc handle(req: Request) {.async, gcsafe.} =
      let path = req.url.path
      if req.reqMethod notin {HttpGet, HttpHead}:
        await req.respond(Http405, "Method not allowed\n",
                          newHttpHeaders({"Allow": "GET, HEAD"}))
      elif path == "/metrics":
        await req.respond(Http200, prometheusText(st.info, st.latest, st.version, st.sampleSeconds),
                          newHttpHeaders({"Content-Type": "text/plain; version=0.0.4; charset=utf-8"}))
      elif path == "/api/snapshot":
        await req.respond(Http200, st.snapshotJson,
                          newHttpHeaders({"Content-Type": "application/json"}))
      elif path == "/":
        await req.respond(Http200, index(st),
                          newHttpHeaders({"Content-Type": "text/plain; charset=utf-8"}))
      else:
        await req.respond(Http404, "Not found\n",
                          newHttpHeaders({"Content-Type": "text/plain; charset=utf-8"}))

    let server = newAsyncHttpServer()
    server.listen(port, host)
    greet(host, port, intervalMs, version)
    asyncCheck sampleLoop(st, intervalMs)
    while true:
      if server.shouldAcceptRequest():
        waitFor server.acceptRequest(handle)
      else:
        waitFor sleepAsync(100)
