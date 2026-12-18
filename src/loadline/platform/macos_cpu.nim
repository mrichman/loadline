## Apple Silicon CPU details: core kinds (efficiency/performance), per-core
## frequency and die temperature. The CoreFoundation-heavy work lives in
## `c/macos_cpu.c`; see the comment at its top for the data sources.
## Intel Macs get empty results.

import ../types

{.compile: "c/macos_cpu.c".}
{.passL: "-framework IOKit -framework CoreFoundation -lIOReport".}

proc ll_core_kinds(dst: ptr char; max: cint): cint {.importc, cdecl.}
proc ll_cpu_freqs(dst: ptr cdouble; max: cint): cint {.importc, cdecl.}
proc ll_cpu_temp(): cdouble {.importc, cdecl.}

const maxCpus = 256

proc coreKinds*(): seq[CoreKind] =
  var buf: array[maxCpus, char]
  let n = ll_core_kinds(addr buf[0], maxCpus)
  for i in 0 ..< n:
    result.add(case buf[i]
               of 'E': ckEfficiency
               of 'P': ckPerformance
               else: ckUnknown)

proc cpuFreqs*(): seq[float] =
  ## MHz per logical CPU since the previous call; -1 for idle cores.
  var buf: array[maxCpus, cdouble]
  let n = ll_cpu_freqs(addr buf[0], maxCpus)
  result = newSeq[float](n)
  for i in 0 ..< n: result[i] = buf[i]

proc cpuTemp*(): float = ll_cpu_temp()
