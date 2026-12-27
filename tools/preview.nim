## Serves src/ui on 127.0.0.1 so the interface can be worked on in a normal
## browser, where app.js falls back to its mock backend.
##
##   nim r tools/preview.nim [port]     (default 8000)
##
## Files are read again for every request and never cached, so a reload always
## shows the latest edit.

import std/[asyncdispatch, asynchttpserver, mimetypes, os, strutils, uri]

const
  uiDir = currentSourcePath().parentDir.parentDir / "src" / "ui"
  plainText = "text/plain; charset=utf-8"

proc findFile(urlPath: string): string =
  ## The file in `uiDir` that a URL path names, or "" if there is none. Requests
  ## are matched against the files that exist instead of being joined to the
  ## directory, so "../" has nothing to escape through.
  var wanted = decodeUrl(urlPath, decodePlus = false).strip(trailing = false, chars = {'/'})
  if wanted.len == 0: wanted = "index.html"
  for file in walkDirRec(uiDir, relative = true):
    if file.replace('\\', '/') == wanted: return uiDir / file

proc contentType(mimes: MimeDB; file: string): string =
  result = mimes.getMimetype(file.splitFile.ext)
  if result.startsWith("text/") or result.endsWith("javascript") or result.endsWith("json"):
    result.add "; charset=utf-8"

proc main() =
  var port = 8000
  if paramCount() > 0:
    port = try: parseInt(paramStr(1)) except ValueError: 0
    if port notin 1 .. 65535: quit "Not a port number: " & paramStr(1)

  let mimes = newMimetypes()

  proc handle(req: Request) {.async, gcsafe.} =
    if req.reqMethod != HttpGet:
      await req.respond(Http405, "Method not allowed\n",
                        newHttpHeaders({"Allow": "GET", "Content-Type": plainText}))
      return
    let file = findFile(req.url.path)
    if file.len == 0:
      await req.respond(Http404, "Not found\n", newHttpHeaders({"Content-Type": plainText}))
    else:
      await req.respond(Http200, readFile(file),
                        newHttpHeaders({"Content-Type": mimes.contentType(file),
                                        "Cache-Control": "no-store"}))

  let server = newAsyncHttpServer()
  try:
    server.listen(Port(port), "127.0.0.1")
  except OSError as e:
    quit "Can't listen on port " & $port & ": " & e.msg.splitLines[0]
  echo "http://127.0.0.1:", port, "/  (Ctrl-C to stop)"
  while true:
    if server.shouldAcceptRequest():
      waitFor server.acceptRequest(handle)
    else:
      waitFor sleepAsync(100)

main()
