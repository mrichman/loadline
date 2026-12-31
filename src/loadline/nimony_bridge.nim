## bridge.nim for Nimony: the same `{.api.}` and `{.jsEvent.}` pragmas and
## `bindApi`. Its macros can't look up the declaration of a type or pass data to
## each other, so every `{.api.}` proc registers itself when the program starts,
## and the TypeScript declarations are generated only by the Nim 2 build.

{.feature: "v2".}

import std/[macros, syncio]
import compat, webview, nimony_json
export nimony_json

const apiPrefix* = "__ll_"

type Handler* = proc (args: JsonNode): string {.nimcall, raises.}

var
  boundView = Webview(nil)
  names: seq[string] = @[]
  handlers: seq[Handler] = @[]

proc register*(name: string; handler: Handler) =
  names.add apiPrefix & name
  handlers.add handler

proc toJs*[T](x: T): string =
  ## JSON for the page: enums by name, `none` as null.
  var tree = toJson(x)
  $tree

proc arg*[T](args: JsonNode; i: int): T {.raises.} =
  ## The i-th JS argument as a T; missing or null gives T's default.
  result = default(T)
  var k = 0
  for a in items(args):
    if k == i and kind(a) != JNull: result = read(a, T)
    inc k

proc handle(index: int; req: string): string {.raises.} =
  let handler = handlers[index]
  var tree = parseJson(req)
  handler(tree.root)

proc onCall(id, req: cstring; arg: pointer) {.cdecl.} =
  ## One trampoline for every bound function; `arg` is the handler's index and
  ## `req` the JS arguments as a JSON array.
  let index = cast[int](arg)
  try:
    boundView.respond(id, 0, handle(index, $req))
  except ErrorCode as e:
    boundView.respond(id, 1, toJs(names[index] & ": " & $e))

proc bindApi*(view: Webview) =
  ## Registers every `{.api.}` proc with `view`.
  boundView = view
  for i in 0 ..< names.len: view.bindRaw(names[i], onCall, cast[pointer](i))

proc callJs*(name, args: string) =
  ## Calls `window.<name>(args)` if the page defines it. UI thread only.
  if boundView.isNil: return
  boundView.eval("window." & name & " && window." & name & "(" & args & ")")

template registerProc*(name: string; call: untyped) =
  ## For `api`.
  block:
    proc handler(args {.inject.}: JsonNode): string {.nimcall, raises.} = toJs(call)
    register(name, handler)

template registerVoid*(name: string; call: untyped) =
  ## For `api`.
  block:
    proc handler(args {.inject.}: JsonNode): string {.nimcall, raises.} =
      call
      result = "null"
    register(name, handler)

macro api*(input: untyped): untyped =
  ## Exposes a proc to the page as `window.__ll_<name>`.
  let p = if input.kind == nnkStmtList: input[0] else: input
  let name = p[0].strVal
  let params = p[4]
  var call = newCall(ident(name))
  for i in 0 ..< params.len:
    call.add newCall(newTree(nnkBracketExpr, ident("arg"), params[i][3]), ident("args"),
                     newIntLitNode(i))
  result = newStmtList()
  result.add p
  result.add newCall(if p[5].kind == nnkEmpty: "registerVoid" else: "registerProc",
                     newStrLitNode(name), call)

macro jsEvent*(input: untyped): untyped =
  ## Turns a proc with `discard` for a body into a call to `window.<name>(...)` in the page.
  let p = if input.kind == nnkStmtList: input[0] else: input
  let params = p[4]
  var args = newStrLitNode("")
  for i in 0 ..< params.len:
    if i > 0: args = newCall("&", args, newStrLitNode(", "))
    args = newCall("&", args, newCall("toJs", ident(params[i][0].strVal)))
  result = newStmtList()
  result.add newTree(nnkProcDef, p[0], p[1], p[2], p[3], p[4], p[5], newEmptyNode(), p[7],
                     newStmtList(newCall("callJs", newStrLitNode(p[0].strVal), args)))
