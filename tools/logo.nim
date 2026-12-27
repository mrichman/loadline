## The Loadline logo: its geometry and colors, and the drawing as SVG. Shared by
## make_icon.nim and make_lockup.nim, so the lockup always matches the icon.
##
## A flat indigo-to-violet rounded square with a white pulse line, the same
## design as the logo in src/ui/index.html. It follows Apple's icon grid: an
## 824 px body on a 1024 px canvas.

import std/[os, sequtils, strformat, strutils]

type
  Rgb* = tuple[r, g, b: int]
  Point* = tuple[x, y: float]

const
  canvas* = 1024
  body* = 824
  inset* = (canvas - body) div 2
  radius* = 185
  top*: Rgb = (129, 140, 248)       # gradient, top left: #818cf8
  bottom*: Rgb = (109, 40, 217)     # and bottom right: #6d28d9
  shadowOffset* = 12
  shadowBlur* = 18                  # standard deviation
  shadowAlpha* = 90 / 255
  unit = body / 32                  # the UI's logo has a 32x32 view box
  strokeWidth* = 2.4 * unit
  pulse* = [(5, 18), (10, 18), (13, 10), (17, 23), (20, 14), (22, 18), (27, 18)]
    .mapIt((x: inset + it[0].float * unit, y: inset + it[1].float * unit))

  assetsDir* = currentSourcePath().parentDir.parentDir / "assets"

proc num*(v: float; digits = 3): string =
  ## At most `digits` decimals, without trailing zeros: "357.5", "615", "0".
  result = formatFloat(v, ffDecimal, digits)
  result.trimZeros()
  if result == "-0": result = "0"

proc hex(c: Rgb): string = &"#{c.r:02x}{c.g:02x}{c.b:02x}"

proc svgDefs*(): string = &"""
    <linearGradient id="body" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="{hex(top)}"/>
      <stop offset="1" stop-color="{hex(bottom)}"/>
    </linearGradient>
    <filter id="shadow" x="-10%" y="-10%" width="120%" height="125%">
      <feGaussianBlur stdDeviation="{shadowBlur}"/>
    </filter>
"""

proc svgShapes*(): string =
  let points = pulse.mapIt(num(it.x) & "," & num(it.y)).join(" ")
  &"""
  <rect x="{inset}" y="{inset + shadowOffset}" width="{body}" height="{body}" rx="{radius}"
        fill="#000" fill-opacity="{shadowAlpha:.3f}" filter="url(#shadow)"/>
  <rect x="{inset}" y="{inset}" width="{body}" height="{body}" rx="{radius}" fill="url(#body)"/>
  <polyline points="{points}" fill="none" stroke="#fff" stroke-width="{num(strokeWidth)}"
            stroke-linecap="round" stroke-linejoin="round"/>
"""

proc svgDocument*(width, height: int; viewBox, content: string): string = &"""
<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="{viewBox}">
  <title>Loadline</title>
  <defs>
{svgDefs()}  </defs>
{content}</svg>
"""
