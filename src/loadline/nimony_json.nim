## JSON for Nimony as the page expects it: std/json there, plus what Nim 2's
## std/jsonutils does for `Option` and for reading settings.

{.feature: "v2".}

import std/[json, options]
export json, options

proc toJson*[T](t: var JsonTree; x: Option[T]; opts: JsonOptions) =
  ## `none` as null.
  if x.isSome: toJson(t, x.get, opts)
  else: t.addNull()

proc fromJson*[T](c: var JsonNode; t: typedesc[Option[T]]; opts: var JsonOptions): Option[T] {.raises.} =
  if kind(c) == JNull:
    result = none[T]()
    skip(c.c)
  else: result = some(fromJson(c, T, opts))

proc read*[T](node: JsonNode; t: typedesc[T]): T {.raises.} =
  ## Missing object fields get their type's default, unknown ones are ignored.
  var c = node
  var opts = JsonOptions(allowMissingKeys: true, allowExtraKeys: true)
  result = fromJson(c, T, opts)

proc readOnto*[T: SomeInteger | bool | string | enum](node: JsonNode; x: var T) {.raises.} =
  x = read(node, T)

proc readOnto*[T](node: JsonNode; x: var Option[T]) {.raises.} = x = read(node, Option[T])

proc readOnto*[O: object](node: JsonNode; x: var O) {.raises.} =
  ## Like `read`, but what is missing keeps the value it has in `x`.
  if kind(node) != JObject: raise ValueError
  for name, field in fieldPairs(x):
    for key, value in pairs(node):
      if key == name: readOnto(value, field)
