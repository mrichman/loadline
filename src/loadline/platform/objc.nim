## Calling Objective-C from Nim, and writing Objective-C classes in Nim,
## through the Objective-C runtime.
##
##   let app = objcClass("NSWorkspace").get("sharedWorkspace")
##
##   let class = subclass("ClickTarget", "NSObject"):
##     proc clicked(self, sender: ObjcId) {.selector: "clicked:".} =
##       echo "clicked"
##
## The number of arguments is checked against the selector at compile time.
## Their types are not: a call has to pass what the method's documentation
## says, so `1.0` for a CGFloat, `1` for an NSInteger and `1'u` for an
## NSUInteger or a set of flags.
##
## Memory follows Objective-C's rules: what `new`, `alloc` or `copy` returned
## is ours to `release`, anything else belongs to the autorelease pool.

when defined(nimony):
  {.feature: "v2".}

import std/macros
when not defined(nimony): import std/strutils
import ../compat

type
  ObjcId* = distinct pointer
  Sel* = pointer

  # As in AppKit. `bycopy`, because Nim passes larger objects by reference.
  NSPoint* {.bycopy.} = object
    x*, y*: float
  NSSize* {.bycopy.} = object
    w*, h*: float
  NSRect* {.bycopy.} = object
    x*, y*, w*, h*: float

{.push importc, header: "<objc/runtime.h>".}
proc objc_getClass(name: cstring): pointer
proc sel_registerName(name: cstring): Sel
proc objc_allocateClassPair(super: pointer; name: cstring; extra: csize_t): pointer
proc objc_registerClassPair(class: pointer)
proc class_addMethod(class: pointer; name: Sel; imp: pointer; types: cstring): bool
{.pop.}
proc objc_msgSend() {.importc, header: "<objc/message.h>".}
when defined(amd64):
  proc objc_msgSend_stret() {.importc, header: "<objc/message.h>".}
proc objc_autoreleasePoolPush(): pointer {.importc, cdecl.}
proc objc_autoreleasePoolPop(pool: pointer) {.importc, cdecl.}

const nilId* = ObjcId(nil)

proc isNil*(x: ObjcId): bool = pointer(x) == nil
proc `==`*(a, b: ObjcId): bool = pointer(a) == pointer(b)

proc objcClass*(name: string): ObjcId =
  var name = name
  ObjcId(objc_getClass(name.toCString))
proc sel*(name: string): Sel =
  var name = name
  sel_registerName(name.toCString)

# ------------------------------------------------------------------ calling

when defined(nimony):
  # Its macros can't ask for the type of an argument, so there is one generic
  # proc for each number of arguments instead. Nim 2 compiles the same calls,
  # and is the one that checks their number against the selector.
  when defined(amd64):
    {.error: "methods that return a struct need objc_msgSend_stret on Intel Macs".}

  proc send*[R](self: ObjcId; r: typedesc[R]; name: string): R =
    cast[proc (self: ObjcId; cmd: Sel): R {.cdecl.}](objc_msgSend)(self, sel(name))
  proc call*(self: ObjcId; name: string) =
    cast[proc (self: ObjcId; cmd: Sel) {.cdecl.}](objc_msgSend)(self, sel(name))
  proc get*(self: ObjcId; name: string): ObjcId = send(self, ObjcId, name)

  proc send*[R, A](self: ObjcId; r: typedesc[R]; name: string; a: A): R =
    cast[proc (self: ObjcId; cmd: Sel; a: A): R {.cdecl.}](objc_msgSend)(self, sel(name), a)
  proc call*[A](self: ObjcId; name: string; a: A) =
    cast[proc (self: ObjcId; cmd: Sel; a: A) {.cdecl.}](objc_msgSend)(self, sel(name), a)
  proc get*[A](self: ObjcId; name: string; a: A): ObjcId = send(self, ObjcId, name, a)

  proc send*[R, A, B](self: ObjcId; r: typedesc[R]; name: string; a: A; b: B): R =
    cast[proc (self: ObjcId; cmd: Sel; a: A; b: B): R {.cdecl.}](objc_msgSend)(self, sel(name), a, b)
  proc call*[A, B](self: ObjcId; name: string; a: A; b: B) =
    cast[proc (self: ObjcId; cmd: Sel; a: A; b: B) {.cdecl.}](objc_msgSend)(self, sel(name), a, b)
  proc get*[A, B](self: ObjcId; name: string; a: A; b: B): ObjcId = send(self, ObjcId, name, a, b)

  proc send*[R, A, B, C](self: ObjcId; r: typedesc[R]; name: string; a: A; b: B; c: C): R =
    cast[proc (self: ObjcId; cmd: Sel; a: A; b: B; c: C): R {.cdecl.}](objc_msgSend)(self, sel(name), a, b, c)
  proc call*[A, B, C](self: ObjcId; name: string; a: A; b: B; c: C) =
    cast[proc (self: ObjcId; cmd: Sel; a: A; b: B; c: C) {.cdecl.}](objc_msgSend)(self, sel(name), a, b, c)
  proc get*[A, B, C](self: ObjcId; name: string; a: A; b: B; c: C): ObjcId = send(self, ObjcId, name, a, b, c)

  proc send*[R, A, B, C, D](self: ObjcId; r: typedesc[R]; name: string; a: A; b: B; c: C; d: D): R =
    cast[proc (self: ObjcId; cmd: Sel; a: A; b: B; c: C; d: D): R {.cdecl.}](objc_msgSend)(self, sel(name), a, b, c, d)
  proc call*[A, B, C, D](self: ObjcId; name: string; a: A; b: B; c: C; d: D) =
    cast[proc (self: ObjcId; cmd: Sel; a: A; b: B; c: C; d: D) {.cdecl.}](objc_msgSend)(self, sel(name), a, b, c, d)
  proc get*[A, B, C, D](self: ObjcId; name: string; a: A; b: B; c: C; d: D): ObjcId = send(self, ObjcId, name, a, b, c, d)

  proc send*[R, A, B, C, D, E](self: ObjcId; r: typedesc[R]; name: string; a: A; b: B; c: C; d: D; e: E): R =
    cast[proc (self: ObjcId; cmd: Sel; a: A; b: B; c: C; d: D; e: E): R {.cdecl.}](objc_msgSend)(self, sel(name), a, b, c, d, e)
  proc call*[A, B, C, D, E](self: ObjcId; name: string; a: A; b: B; c: C; d: D; e: E) =
    cast[proc (self: ObjcId; cmd: Sel; a: A; b: B; c: C; d: D; e: E) {.cdecl.}](objc_msgSend)(self, sel(name), a, b, c, d, e)
  proc get*[A, B, C, D, E](self: ObjcId; name: string; a: A; b: B; c: C; d: D; e: E): ObjcId = send(self, ObjcId, name, a, b, c, d, e)

  proc send*[R, A, B, C, D, E, F](self: ObjcId; r: typedesc[R]; name: string; a: A; b: B; c: C; d: D; e: E; f: F): R =
    cast[proc (self: ObjcId; cmd: Sel; a: A; b: B; c: C; d: D; e: E; f: F): R {.cdecl.}](objc_msgSend)(self, sel(name), a, b, c, d, e, f)
  proc call*[A, B, C, D, E, F](self: ObjcId; name: string; a: A; b: B; c: C; d: D; e: E; f: F) =
    cast[proc (self: ObjcId; cmd: Sel; a: A; b: B; c: C; d: D; e: E; f: F) {.cdecl.}](objc_msgSend)(self, sel(name), a, b, c, d, e, f)
  proc get*[A, B, C, D, E, F](self: ObjcId; name: string; a: A; b: B; c: C; d: D; e: E; f: F): ObjcId = send(self, ObjcId, name, a, b, c, d, e, f)

  # How the runtime writes down a type (see "Type Encodings" in its guide).
  proc encoding*(T: typedesc[ObjcId]): string = "@"
  proc encoding*(T: typedesc[bool]): string = "B"
  proc encoding*(T: typedesc[int]): string = "q"
  proc encoding*(T: typedesc[uint]): string = "Q"
  proc encoding*(T: typedesc[float]): string = "d"
  proc encoding*(T: typedesc[NSPoint]): string = "{CGPoint=dd}"
  proc encoding*(T: typedesc[NSSize]): string = "{CGSize=dd}"
  proc encoding*(T: typedesc[NSRect]): string = "{CGRect={CGPoint=dd}{CGSize=dd}}"

  proc addMethod*(class: ObjcId; name: string; impl: pointer; types: string) =
    ## For `addMethods`.
    var types = types
    discard class_addMethod(pointer(class), sel(name), impl, types.toCString)

  macro addMethods*(class: untyped; methods: untyped): untyped =
    ## Adds the procs in `methods` to an existing class. The first parameter of
    ## each is the object; methods the class already has stay as they are.
    result = newStmtList()
    for i in 0 ..< methods.len:
      let m = methods[i]
      if m.kind != nnkProcDef: continue
      let name = m[6][0][1]   # of {.selector: "…".}
      var types = if m[5].kind == nnkEmpty: newStrLitNode("v") else: newCall("encoding", m[5])
      types = newCall("&", types, newStrLitNode("@:"))
      # proc (self, a: T)  becomes  proc (self: ObjcId; cmd: Sel; a: T)
      let params = newTree(nnkFormalParams)
      params.add m[4][0]
      params.add newTree(nnkIdentDefs, ident("cmd"), newEmptyNode(), newEmptyNode(), ident("Sel"),
                         newEmptyNode())
      for k in 1 ..< m[4].len:
        params.add m[4][k]
        types = newCall("&", types, newCall("encoding", m[4][k][3]))
      let impl = ident("method" & $i & m[0].strVal)
      result.add newTree(nnkProcDef, impl, m[1], m[2], m[3], params, m[5],
                         newTree(nnkPragma, ident("cdecl")), m[7], m[8])
      result.add newCall("addMethod", class, name,
                         newTree(nnkCast, ident("pointer"), impl), types)

else:
  template dispatcher(R: typedesc): untyped =
    ## Intel Macs have a second entry point for methods that return a struct too
    ## large for registers.
    when defined(amd64) and R isnot void:
      when sizeof(R) > 16: objc_msgSend_stret else: objc_msgSend
    else: objc_msgSend

  macro send*(self: ObjcId; R: untyped; selector: static string;
              args: varargs[untyped]): untyped =
    ## `[self selector: args…]`, returning an `R`.
    ##
    ## objc_msgSend has to be called with the exact signature of the method, so
    ## it is cast to one built from the types of the arguments.
    if selector.count(':') != args.len:
      error("'" & selector & "' takes " & $selector.count(':') & " argument(s), got " & $args.len, self)
    var params = @[R, newIdentDefs(ident"self", bindSym"ObjcId"),
                   newIdentDefs(ident"cmd", bindSym"Sel")]
    for i, a in args:
      params.add newIdentDefs(ident("arg" & $i), newCall(bindSym"typeof", a))
    let signature = nnkProcTy.newTree(nnkFormalParams.newTree(params), nnkPragma.newTree(
      ident"cdecl", ident"gcsafe", newColonExpr(ident"raises", nnkBracket.newTree)))
    result = newCall(nnkCast.newTree(signature, newCall(bindSym"dispatcher", R)),
                     self, newCall(bindSym"sel", newLit(selector)))
    for a in args: result.add a

  template get*(self: ObjcId; selector: static string; args: varargs[untyped]): ObjcId =
    ## `send` for a method that returns an object.
    send(self, ObjcId, selector, args)

  template call*(self: ObjcId; selector: static string; args: varargs[untyped]) =
    ## `send` for a method that returns nothing.
    send(self, void, selector, args)

  # ------------------------------------------------------------------ classes

  template selector*(name: string) {.pragma.}
    ## The Objective-C name of a method in `subclass` or `addMethods`.

  proc encoding(T: typedesc): string {.compileTime.} =
    ## How the runtime writes down a type (see "Type Encodings" in its guide).
    when T is void: "v"
    elif T is ObjcId: "@"
    elif T is bool: (when defined(arm64): "B" else: "c")
    elif T is int: "q"
    elif T is uint: "Q"
    elif T is float: "d"
    elif T is NSPoint: "{CGPoint=dd}"
    elif T is NSSize: "{CGSize=dd}"
    elif T is NSRect: "{CGRect={CGPoint=dd}{CGSize=dd}}"
    else: {.error: "no Objective-C encoding for " & $T.}

  macro addMethods*(class: ObjcId; methods: untyped): untyped =
    ## Adds the procs in `methods` to an existing class. The first parameter of
    ## each is the object; methods the class already has stay as they are.
    result = newStmtList()
    let target = genSym(nskLet, "class")
    result.add newLetStmt(target, class)
    for m in methods:
      if m.kind == nnkCommentStmt: continue
      m.expectKind nnkProcDef
      let pragma = m.pragma
      if pragma.kind != nnkPragma or pragma.len != 1 or not pragma[0][0].eqIdent("selector"):
        error("expected {.selector: \"…\".}", m)
      let name = pragma[0][1]

      var types: seq[NimNode]   # one per parameter, "a, b: T" split up
      for group in m.params[1 .. ^1]:
        for _ in 0 ..< group.len - 2: types.add group[^2]
      if types.len != name.strVal.count(':') + 1:
        error("'" & name.strVal & "' doesn't match the number of parameters", m)

      let returns = if m.params[0].kind == nnkEmpty: ident"void" else: m.params[0]
      var enc = infix(newCall(bindSym"encoding", returns), "&", newLit"@:")
      for t in types[1 .. ^1]: enc = infix(enc, "&", newCall(bindSym"encoding", t))

      # proc (self, a: T)  becomes  proc (self: ObjcId; cmd: Sel; a: T)
      let impl = genSym(nskProc, $m.name)
      let first = m.params[1]
      var params = @[m.params[0], newIdentDefs(first[0], first[^2]),
                     newIdentDefs(genSym(nskParam, "cmd"), bindSym"Sel")]
      if first.len > 3:
        params.add nnkIdentDefs.newTree(first[1 .. ^1])
      params.add m.params[2 .. ^1]
      result.add newProc(impl, params, m.body, pragmas = nnkPragma.newTree(ident"cdecl"))
      let add = bindSym"class_addMethod"
      let selProc = bindSym"sel"
      result.add quote do:
        block:
          const types = `enc`
          discard `add`(pointer(`target`), `selProc`(`name`), cast[pointer](`impl`), types.cstring)

proc newClass*(name, super: string): ObjcId =
  ## For `subclass`.
  var name = name
  ObjcId(objc_allocateClassPair(pointer(objcClass(super)), name.toCString, 0))

proc registerClass*(class: ObjcId) = objc_registerClassPair(pointer(class))   ## For `subclass`.

template subclass*(name, super: string; methods: untyped): ObjcId =
  ## Registers a new class with the given methods. Names are global to the
  ## program, so this can run only once for each.
  block:
    let class = newClass(name, super)
    addMethods(class, methods)
    registerClass(class)
    class

# ------------------------------------------------------------------ blocks

type Block = object   # the compiler's layout, see "Block Implementation Specification"
  isa: pointer
  flags, reserved: int32
  invoke, descriptor: pointer

var
  globalBlockClass {.importc: "_NSConcreteGlobalBlock".}: array[32, pointer]
  blockDescriptor = [0'u, sizeof(Block).uint]

proc blockCalling*(handler: pointer): ObjcId =
  ## For `newBlock`.
  const isGlobal = 1'i32 shl 28
  let b = cast[ptr Block](alloc0(sizeof(Block)))
  b[] = Block(isa: addr globalBlockClass, flags: isGlobal, invoke: handler,
              descriptor: addr blockDescriptor)
  ObjcId(b)

template newBlock*(handler: untyped): ObjcId =
  ## A block (`^{ … }`) that calls a cdecl proc, whose first parameter is the
  ## block itself. It captures nothing and is never freed: make one per proc
  ## and keep it.
  blockCalling(cast[pointer](handler))

# ------------------------------------------------------------------ Foundation

proc nsString*(s: string): ObjcId =
  ## "" if `s` isn't valid UTF-8, since most methods can't take nil.
  var s = s
  result = objcClass("NSString").get("stringWithUTF8String:", s.toCString)
  if result.isNil: result = objcClass("NSString").get("string")

proc text*(s: ObjcId): string =
  ## From an NSString; "" for nil.
  result = if s.isNil: "" else: textAt(s.send(pointer, "UTF8String"))

iterator items*(array: ObjcId): ObjcId {.sideEffect.} =
  ## Over an NSArray.
  for i in 0'u ..< array.send(uint, "count"): yield array.get("objectAtIndex:", i)

proc nsDictionary*(pairs: openArray[(ObjcId, ObjcId)]): ObjcId =
  result = objcClass("NSMutableDictionary").get("dictionary")
  for (key, value) in pairs: result.call("setObject:forKey:", value, key)

template autoreleasePool*(body: untyped) =
  ## Frees the temporary objects made in `body`, as `@autoreleasepool` does.
  let pool = objc_autoreleasePoolPush()
  try: body
  finally: objc_autoreleasePoolPop(pool)
