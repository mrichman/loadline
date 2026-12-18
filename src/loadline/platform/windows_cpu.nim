## Windows CPU details: core kinds and current frequency.
##
## * kinds: `GetLogicalProcessorInformationEx` gives every core an
##   EfficiencyClass; on hybrid CPUs (Intel 12th gen+, Snapdragon X) the lowest
##   class is the efficiency cores
## * frequency: base clock (`CallNtPowerInformation`) × the PDH counter
##   "% Processor Performance", which is how Task Manager computes "Speed"
##
## Windows has no unprivileged CPU temperature API, so temperature stays unknown.

import ../types

{.passL: "-lpdh -lpowrprof".}
{.emit: """/*INCLUDESECTION*/
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#include <windows.h>
#include <pdh.h>
#include <pdhmsg.h>
#include <powerbase.h>
#include <stdlib.h>
#include <wchar.h>

/* documented but not declared in the SDK headers */
typedef struct {
  ULONG Number, MaxMhz, CurrentMhz, MhzLimit, MaxIdleState, CurrentIdleState;
} LL_PROCESSOR_POWER_INFORMATION;

/* One 'E'/'P' per logical CPU (group 0); returns 0 when every core has the same class. */
static int ll_core_kinds(char *out, int max) {
  DWORD len = 0;
  GetLogicalProcessorInformationEx(RelationProcessorCore, NULL, &len);
  if (len == 0) return 0;
  char *buf = (char *)malloc(len);
  int n = 0, minClass = 255, maxClass = 0;
  unsigned char cls[256] = {0};
  if (buf && GetLogicalProcessorInformationEx(RelationProcessorCore,
        (PSYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX)buf, &len)) {
    for (DWORD off = 0; off < len;) {
      PSYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX e = (PSYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX)(buf + off);
      /* PROCESSOR_RELATIONSHIP: BYTE Flags; BYTE EfficiencyClass; ... (older MinGW
         headers call the second byte Reserved, so read it by offset) */
      unsigned char c = ((unsigned char *)&e->Processor)[1];
      KAFFINITY mask = e->Processor.GroupMask[0].Group == 0 ? e->Processor.GroupMask[0].Mask : 0;
      for (int bit = 0; bit < (int)(sizeof(KAFFINITY) * 8) && bit < max && bit < 256; bit++) {
        if (mask & ((KAFFINITY)1 << bit)) {
          cls[bit] = c;
          if (bit + 1 > n) n = bit + 1;
        }
      }
      if (c < minClass) minClass = c;
      if (c > maxClass) maxClass = c;
      off += e->Size;
    }
  }
  free(buf);
  if (n == 0 || minClass == maxClass) return 0;
  for (int i = 0; i < n; i++) out[i] = cls[i] == minClass ? 'E' : 'P';
  return n;
}

static PDH_HQUERY ll_cpu_query;
static PDH_HCOUNTER ll_cpu_perf;
static ULONG ll_base_mhz[256];
static int ll_cpu_ready = -1;

/* MHz per logical CPU (group 0), -1 where unknown; returns 0 until the
   rate counter has two samples or when the counter is unavailable. */
static int ll_cpu_freqs(double *out, int max) {
  if (ll_cpu_ready < 0) {
    ll_cpu_ready = 0;
    SYSTEM_INFO si;
    GetSystemInfo(&si);
    ULONG cpus = si.dwNumberOfProcessors > 256 ? 256 : si.dwNumberOfProcessors;
    LL_PROCESSOR_POWER_INFORMATION ppi[256];
    if (CallNtPowerInformation(ProcessorInformation, NULL, 0, ppi,
                               cpus * sizeof(ppi[0])) == 0)
      for (ULONG i = 0; i < cpus; i++) ll_base_mhz[i] = ppi[i].MaxMhz;
    if (PdhOpenQueryW(NULL, 0, &ll_cpu_query) == ERROR_SUCCESS &&
        PdhAddEnglishCounterW(ll_cpu_query, L"\\Processor Information(*)\\% Processor Performance",
                              0, &ll_cpu_perf) == ERROR_SUCCESS)
      ll_cpu_ready = 1;
  }
  if (ll_cpu_ready != 1 || PdhCollectQueryData(ll_cpu_query) != ERROR_SUCCESS) return 0;
  DWORD size = 0, count = 0;
  if (PdhGetFormattedCounterArrayW(ll_cpu_perf, PDH_FMT_DOUBLE | PDH_FMT_NOCAP100, &size,
                                   &count, NULL) != (PDH_STATUS)PDH_MORE_DATA) return 0;
  PDH_FMT_COUNTERVALUE_ITEM_W *items = (PDH_FMT_COUNTERVALUE_ITEM_W *)malloc(size);
  int n = 0;
  if (items && PdhGetFormattedCounterArrayW(ll_cpu_perf, PDH_FMT_DOUBLE | PDH_FMT_NOCAP100,
                                            &size, &count, items) == ERROR_SUCCESS) {
    for (int i = 0; i < max && i < 256; i++) out[i] = -1;
    for (DWORD i = 0; i < count; i++) {
      /* instances are "<group>,<cpu>" plus "_Total" and "<group>,_Total" */
      const wchar_t *name = items[i].szName;
      if (wcsncmp(name, L"0,", 2) != 0 || name[2] == L'_') continue;
      int cpu = _wtoi(name + 2);
      if (cpu < 0 || cpu >= max || cpu >= 256 || items[i].FmtValue.CStatus != ERROR_SUCCESS) continue;
      if (ll_base_mhz[cpu] == 0) continue;
      out[cpu] = ll_base_mhz[cpu] * items[i].FmtValue.doubleValue / 100.0;
      if (cpu + 1 > n) n = cpu + 1;
    }
  }
  free(items);
  return n;
}
""".}

proc ll_core_kinds(dst: ptr char; max: cint): cint {.importc, nodecl.}
proc ll_cpu_freqs(dst: ptr cdouble; max: cint): cint {.importc, nodecl.}

const maxCpus = 256

proc coreKinds*(): seq[CoreKind] =
  var buf: array[maxCpus, char]
  let n = ll_core_kinds(addr buf[0], maxCpus)
  for i in 0 ..< n:
    result.add(if buf[i] == 'E': ckEfficiency else: ckPerformance)

proc cpuFreqs*(): seq[float] =
  var buf: array[maxCpus, cdouble]
  let n = ll_cpu_freqs(addr buf[0], maxCpus)
  result = newSeq[float](n)
  for i in 0 ..< n: result[i] = buf[i]
