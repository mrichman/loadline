## Linux GPUs, found through DRM in sysfs (/sys/class/drm/cardN/device).
##
## * AMD (amdgpu): `gpu_busy_percent`, `mem_info_vram_*`, hwmon temperature
## * NVIDIA: NVML (libnvidia-ml.so.1, ships with the proprietary driver),
##   loaded at runtime so the binary doesn't depend on it
## * Intel (i915/xe): name only; these drivers don't expose a busy percentage
##
## Names come from the system's pci.ids database when one is installed.
## `sysRoot` and `pciIds` are parameters so the tests can use a fake tree.

import std/[algorithm, dynlib, os, strutils, tables]
import ../types

const
  vendorNames = {0x1002: "AMD", 0x10de: "NVIDIA", 0x8086: "Intel"}.toTable
  pciIdsPaths = ["/usr/share/hwdata/pci.ids", "/usr/share/misc/pci.ids",
                 "/usr/share/pci.ids"]

proc readTrim(path: string): string =
  try: readFile(path).strip except IOError, OSError: ""

proc readHex(path: string): int =
  try: parseHexInt(readTrim(path)) except ValueError: -1

proc readU64(path: string): int64 =
  try: parseBiggestInt(readTrim(path)) except ValueError: -1

# ------------------------------------------------------------------ names

# Per thread: samples are taken on the sampler thread, and a GC'd global
# would make `sample` unusable there (not GC-safe).
var nameCache {.threadvar.}: Table[(int, int), string]

proc pciDeviceName*(vendor, device: int; pciIds = ""): string =
  ## Marketing name from pci.ids, e.g. "Navi 22 [Radeon RX 6700/6700 XT]"
  ## -> "Radeon RX 6700/6700 XT". Empty when unknown.
  if (vendor, device) in nameCache: return nameCache[(vendor, device)]
  let paths = if pciIds.len > 0: @[pciIds] else: @pciIdsPaths
  let vkey = toHex(vendor, 4).toLowerAscii
  let dkey = "\t" & toHex(device, 4).toLowerAscii & "  "
  for path in paths:
    if not fileExists(path): continue
    var inVendor = false
    for line in lines(path):
      if line.len == 0 or line[0] == '#': continue
      if line[0] != '\t':
        if inVendor: break               # past our vendor's block
        inVendor = line.startsWith(vkey & "  ")
      elif inVendor and line.startsWith(dkey):
        let raw = line[dkey.len .. ^1].strip
        let lb = raw.rfind('[')
        result = if lb >= 0 and raw.endsWith("]"): raw[lb + 1 .. ^2] else: raw
        break
    if result.len > 0: break
  nameCache[(vendor, device)] = result

proc displayName(vendor, device: int; pciIds: string): string =
  let vname = vendorNames.getOrDefault(vendor, "GPU")
  let model = pciDeviceName(vendor, device, pciIds)
  if model.len == 0: vname & " GPU (" & toHex(device, 4).toLowerAscii & ")"
  elif model.toLowerAscii.startsWith(vname.toLowerAscii): model
  else: vname & " " & model

# ------------------------------------------------------------------ NVML

type
  NvmlUtil = object
    gpu, memory: cuint
  NvmlMemory = object
    total, free, used: culonglong
  Nvml = object
    lib: LibHandle
    count: proc (n: ptr cuint): cint {.cdecl, gcsafe.}
    handle: proc (i: cuint; dev: ptr pointer): cint {.cdecl, gcsafe.}
    name: proc (dev: pointer; buf: cstring; len: cuint): cint {.cdecl, gcsafe.}
    util: proc (dev: pointer; u: ptr NvmlUtil): cint {.cdecl, gcsafe.}
    mem: proc (dev: pointer; m: ptr NvmlMemory): cint {.cdecl, gcsafe.}
    temp: proc (dev: pointer; sensor: cint; t: ptr cuint): cint {.cdecl, gcsafe.}

var
  nvml: Nvml
  nvmlTried = false

proc loadNvml(): bool =
  if nvmlTried: return nvml.lib != nil
  nvmlTried = true
  let lib = loadLib("libnvidia-ml.so.1")
  if lib == nil: return false
  template sym(T: typedesc; name: string): untyped = cast[T](lib.symAddr(name))
  let init = sym(proc (): cint {.cdecl, gcsafe.}, "nvmlInit_v2")
  nvml = Nvml(lib: lib,
    count: sym(typeof(nvml.count), "nvmlDeviceGetCount_v2"),
    handle: sym(typeof(nvml.handle), "nvmlDeviceGetHandleByIndex_v2"),
    name: sym(typeof(nvml.name), "nvmlDeviceGetName"),
    util: sym(typeof(nvml.util), "nvmlDeviceGetUtilizationRates"),
    mem: sym(typeof(nvml.mem), "nvmlDeviceGetMemoryInfo"),
    temp: sym(typeof(nvml.temp), "nvmlDeviceGetTemperature"))
  if init == nil or nvml.count == nil or nvml.handle == nil or init() != 0:
    unloadLib(lib)
    nvml.lib = nil
    return false
  true

proc nvmlGpus(): seq[GpuReading] =
  var n: cuint
  if nvml.count(addr n) != 0: return
  for i in 0'u32 ..< n:
    var dev: pointer
    if nvml.handle(i, addr dev) != 0: continue
    var g = GpuReading(vendor: "NVIDIA", utilization: -1, temperature: -1)
    var buf: array[96, char]
    if nvml.name != nil and nvml.name(dev, cast[cstring](addr buf[0]), buf.len.cuint) == 0:
      g.name = $cast[cstring](addr buf[0])
    if not g.name.startsWith("NVIDIA"): g.name = "NVIDIA " & g.name
    var u: NvmlUtil
    if nvml.util != nil and nvml.util(dev, addr u) == 0: g.utilization = u.gpu.float
    var m: NvmlMemory
    if nvml.mem != nil and nvml.mem(dev, addr m) == 0:
      g.memUsed = m.used.uint64
      g.memTotal = m.total.uint64
    var t: cuint
    if nvml.temp != nil and nvml.temp(dev, 0, addr t) == 0: g.temperature = t.float
    result.add g

# ------------------------------------------------------------------ sysfs

proc hwmonTemp(devDir: string): float =
  for kind, hw in walkDir(devDir / "hwmon"):
    let milli = readU64(hw / "temp1_input")
    if milli > 0: return milli.float / 1000
  -1.0

proc readGpus*(sysRoot = "/sys"; pciIds = ""; useNvml = true): seq[GpuReading] =
  let haveNvml = useNvml and loadNvml()
  # cardN only (not connectors like card0-HDMI-A-1 or render nodes), in
  # numeric order: directory listing order is arbitrary.
  var cards: seq[(int, string)]
  for kind, card in walkDir(sysRoot / "class" / "drm"):
    let base = card.extractFilename
    if base.len > 4 and base.startsWith("card") and base[4 .. ^1].allCharsInSet(Digits):
      cards.add (parseInt(base[4 .. ^1]), card)
  cards.sort()
  var seen: seq[string]
  for (_, card) in cards:
    let dev = card / "device"
    let real = try: expandFilename(dev) except OSError: dev
    if real in seen: continue
    seen.add real
    # PCI class 0x03xxxx = display controller (VGA, 3D, other).
    if (readHex(dev / "class") shr 16) != 0x03: continue
    let vendor = readHex(dev / "vendor")
    if vendor notin vendorNames: continue      # skip virtual adapters (virtio, QXL, ...)
    if vendor == 0x10de and haveNvml: continue # reported by NVML below
    var g = GpuReading(vendor: vendorNames[vendor], utilization: -1, temperature: -1,
                       name: displayName(vendor, readHex(dev / "device"), pciIds))
    if vendor == 0x1002:
      let busy = readU64(dev / "gpu_busy_percent")
      if busy >= 0: g.utilization = min(busy.float, 100.0)
      let used = readU64(dev / "mem_info_vram_used")
      let total = readU64(dev / "mem_info_vram_total")
      if used >= 0: g.memUsed = used.uint64
      if total > 0: g.memTotal = total.uint64
      # APUs have only a small VRAM carve-out and mostly use system RAM.
      g.unified = total in 0'i64 .. 1024'i64 * 1024 * 1024
    # Intel: i915/xe report neither load nor memory here, and integrated vs.
    # discrete (Arc) can't be told apart reliably, so both stay unknown.
    g.temperature = hwmonTemp(dev)
    result.add g
  if haveNvml:
    result.add nvmlGpus()
