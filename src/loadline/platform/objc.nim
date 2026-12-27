## Calling Objective-C from Nim through its runtime, for the few AppKit calls
## that don't need a class of our own.
##
##   let app = objcClass("NSWorkspace").send(ObjcId, "sharedWorkspace")

type
  ObjcId* = distinct pointer
  Sel = pointer

{.push importc, header: "<objc/runtime.h>".}
proc objc_getClass(name: cstring): pointer
proc sel_registerName(name: cstring): Sel
{.pop.}
proc objc_msgSend() {.importc, header: "<objc/message.h>".}
proc objc_autoreleasePoolPush(): pointer {.importc, cdecl.}
proc objc_autoreleasePoolPop(pool: pointer) {.importc, cdecl.}

proc isNil*(x: ObjcId): bool {.borrow.}

proc objcClass*(name: string): ObjcId = ObjcId(objc_getClass(name.cstring))

# objc_msgSend has to be called with the exact signature of the method, so it
# is cast to one built from the types at the call.

proc send*(self: ObjcId; R: typedesc; selector: string): R =
  type Method = proc (self: ObjcId; sel: Sel): R {.cdecl, gcsafe, raises: [].}
  cast[Method](objc_msgSend)(self, sel_registerName(selector.cstring))

proc send*[A](self: ObjcId; R: typedesc; selector: string; arg: A): R =
  type Method = proc (self: ObjcId; sel: Sel; arg: A): R {.cdecl, gcsafe, raises: [].}
  cast[Method](objc_msgSend)(self, sel_registerName(selector.cstring), arg)

proc nsString*(s: string): ObjcId =
  objcClass("NSString").send(ObjcId, "stringWithUTF8String:", s.cstring)

template autoreleasePool*(body: untyped) =
  ## Frees the temporary objects made in `body`, as `@autoreleasepool` does.
  let pool = objc_autoreleasePoolPush()
  try: body
  finally: objc_autoreleasePoolPop(pool)
