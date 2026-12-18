## `loadline --serve`: an HTTP endpoint for Prometheus (and anything else
## that speaks HTTP), with no window.
##
##   GET /metrics        Prometheus text format (see metrics.nim)
##   GET /api/snapshot   the same JSON as `--dump`
##   GET /               a short index
##
## Samples are taken on a timer, not per request, so the rates cover a fixed
## interval and several scrapers don't skew each other's numbers.

import std/[asyncdispatch, asynchttpserver, json, jsonutils, monotimes, strutils, times]
import sysinfo, metrics

type
  ServeState = ref object
    info: SystemInfo
    sampler: Sampler
    latest: Snapshot
    sampleSeconds: float
    version: string

proc parseAddress*(spec: string): tuple[host: string; port: Port] =
  ## "" -> 127.0.0.1:9100, "9200" -> 127.0.0.1:9200, "0.0.0.0:9100" as given.
  ## Loopback by default: exposing the metrics to the network is opt-in.
  result = ("127.0.0.1", Port(9100))
  if spec.len == 0: return
  let colon = spec.rfind(':')
  let portText = if colon < 0: spec else: spec[colon + 1 .. ^1]
  if colon > 0: result.host = spec[0 ..< colon].strip(chars = {'[', ']'})
  let port = parseInt(portText)
  if port notin 1 .. 65535: raise newException(ValueError, "port out of range: " & portText)
  result.port = Port(port)

proc takeSample(st: ServeState) =
  let t0 = getMonoTime()
  st.latest = st.sampler.sample(topN = 10)
  st.sampleSeconds = (getMonoTime() - t0).inNanoseconds.float / 1e9

proc sampleLoop(st: ServeState; intervalMs: int) {.async.} =
  while true:
    await sleepAsync(intervalMs)
    st.takeSample()

proc snapshotJson(st: ServeState): string =
  let opts = ToJsonOptions(enumMode: joptEnumString, jsonNodeMode: joptJsonNodeAsRef)
  $(%*{"system": st.info.toJson(opts), "sample": st.latest.toJson(opts)})

proc serve*(spec: string; intervalMs: int; version: string) =
  let (host, port) = parseAddress(spec)
  let st = ServeState(info: readSystemInfo(), version: version)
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
      await req.respond(Http200,
        "Loadline " & st.version & " on " & st.info.hostname & "\n\n" &
        "/metrics        Prometheus metrics\n" &
        "/api/snapshot   latest sample as JSON\n",
        newHttpHeaders({"Content-Type": "text/plain; charset=utf-8"}))
    else:
      await req.respond(Http404, "Not found\n",
                        newHttpHeaders({"Content-Type": "text/plain; charset=utf-8"}))

  let server = newAsyncHttpServer()
  server.listen(port, host)
  let shown = if ':' in host: "[" & host & "]" else: host
  echo "Loadline ", version, ": serving http://", shown, ":", port.int, "/metrics",
       " (sampling every ", intervalMs, " ms; Ctrl-C to stop)"
  asyncCheck sampleLoop(st, intervalMs)
  while true:
    if server.shouldAcceptRequest():
      waitFor server.acceptRequest(handle)
    else:
      waitFor sleepAsync(100)
