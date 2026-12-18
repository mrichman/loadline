## Windows GPUs for any vendor, using what Task Manager uses:
##
## * DXGI lists the hardware adapters (name, vendor, dedicated VRAM, LUID)
## * the PDH "GPU Engine" counters give utilization per engine (3D, Copy,
##   VideoDecode, ...). An adapter's load is its busiest engine type, which
##   matches Task Manager's "GPU" column.
## * the PDH "GPU Adapter Memory" counters give dedicated and shared usage
##
## DXGI is COM and PDH works best with wide strings, so that part is a small
## C helper; Nim turns its results into `GpuReading`s.

import std/widestrs
import ../types

{.passL: "-ldxgi -lpdh".}
{.emit: """/*INCLUDESECTION*/
#define COBJMACROS
#include <windows.h>
#include <dxgi.h>
#include <pdh.h>
#include <pdhmsg.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

typedef struct {
  wchar_t name[128];
  unsigned int vendor;
  unsigned long long dedicated;
  unsigned long luidLow;
  long luidHigh;
  double util;
  int hasUtil;
  unsigned long long dedUsed, sharedUsed;
  int hasMem;
} ll_gpu;

/* IID_IDXGIFactory1, spelled out so no extra GUID library is needed. */
static const GUID ll_IID_IDXGIFactory1 =
  {0x770aae78, 0xf26f, 0x4dba, {0xa8, 0x29, 0x25, 0x3c, 0x83, 0xd1, 0xb3, 0x87}};

static PDH_HQUERY ll_query;
static PDH_HCOUNTER ll_engine, ll_dedicated, ll_shared;
static int ll_pdh_state; /* 0 = not tried, 1 = ready, -1 = unavailable */

static void ll_pdh_init(void) {
  if (ll_pdh_state) return;
  ll_pdh_state = -1;
  if (PdhOpenQueryW(NULL, 0, &ll_query) != ERROR_SUCCESS) return;
  /* English counter names work on every display language. */
  if (PdhAddEnglishCounterW(ll_query, L"\\GPU Engine(*)\\Utilization Percentage",
                            0, &ll_engine) != ERROR_SUCCESS) {
    PdhCloseQuery(ll_query);
    return;
  }
  if (PdhAddEnglishCounterW(ll_query, L"\\GPU Adapter Memory(*)\\Dedicated Usage",
                            0, &ll_dedicated) != ERROR_SUCCESS) ll_dedicated = NULL;
  if (PdhAddEnglishCounterW(ll_query, L"\\GPU Adapter Memory(*)\\Shared Usage",
                            0, &ll_shared) != ERROR_SUCCESS) ll_shared = NULL;
  PdhCollectQueryData(ll_query); /* rate counters need a first sample */
  ll_pdh_state = 1;
}

static PDH_FMT_COUNTERVALUE_ITEM_W *ll_items(PDH_HCOUNTER c, DWORD fmt, DWORD *count) {
  DWORD size = 0;
  PDH_FMT_COUNTERVALUE_ITEM_W *items;
  *count = 0;
  if (!c || PdhGetFormattedCounterArrayW(c, fmt, &size, count, NULL) != PDH_MORE_DATA)
    return NULL;
  items = (PDH_FMT_COUNTERVALUE_ITEM_W *)malloc(size);
  if (items && PdhGetFormattedCounterArrayW(c, fmt, &size, count, items) == ERROR_SUCCESS)
    return items;
  free(items);
  *count = 0;
  return NULL;
}

/* Instance names look like "pid_1234_luid_0x00000000_0x0000C2E1_phys_0_eng_3_engtype_3D". */
static int ll_same_adapter(const wchar_t *instance, const ll_gpu *g) {
  const wchar_t *p = wcsstr(instance, L"luid_");
  unsigned long hi, lo;
  return p && swscanf(p, L"luid_0x%lx_0x%lx", &hi, &lo) == 2 &&
         lo == g->luidLow && (long)hi == g->luidHigh;
}

static int ll_valid(const PDH_FMT_COUNTERVALUE_ITEM_W *it) {
  return it->FmtValue.CStatus == PDH_CSTATUS_VALID_DATA ||
         it->FmtValue.CStatus == PDH_CSTATUS_NEW_DATA;
}

static int ll_gpus(ll_gpu *out, int max) {
  IDXGIFactory1 *factory = NULL;
  IDXGIAdapter1 *adapter;
  DXGI_ADAPTER_DESC1 d;
  PDH_FMT_COUNTERVALUE_ITEM_W *eng, *ded, *shr;
  DWORD ne, nd, ns;
  int n = 0;

  if (FAILED(CreateDXGIFactory1(&ll_IID_IDXGIFactory1, (void **)&factory))) return 0;
  for (UINT i = 0; n < max && IDXGIFactory1_EnumAdapters1(factory, i, &adapter) == S_OK; i++) {
    /* Skip WARP / Basic Render Driver (Microsoft, vendor 0x1414). */
    if (SUCCEEDED(IDXGIAdapter1_GetDesc1(adapter, &d)) &&
        !(d.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) && d.VendorId != 0x1414) {
      ll_gpu *g = &out[n++];
      memset(g, 0, sizeof *g);
      wcsncpy(g->name, d.Description, 127);
      g->vendor = d.VendorId;
      g->dedicated = d.DedicatedVideoMemory;
      g->luidLow = d.AdapterLuid.LowPart;
      g->luidHigh = d.AdapterLuid.HighPart;
    }
    IDXGIAdapter1_Release(adapter);
  }
  IDXGIFactory1_Release(factory);

  ll_pdh_init();
  if (ll_pdh_state != 1 || PdhCollectQueryData(ll_query) != ERROR_SUCCESS) return n;

  eng = ll_items(ll_engine, PDH_FMT_DOUBLE | PDH_FMT_NOCAP100, &ne);
  ded = ll_items(ll_dedicated, PDH_FMT_LARGE, &nd);
  shr = ll_items(ll_shared, PDH_FMT_LARGE, &ns);
  for (int gi = 0; gi < n; gi++) {
    ll_gpu *g = &out[gi];
    wchar_t types[16][32];
    double sums[16];
    int nt = 0;
    for (DWORD k = 0; k < ne; k++) {
      const wchar_t *et;
      int t;
      if (!ll_valid(&eng[k]) || !ll_same_adapter(eng[k].szName, g)) continue;
      et = wcsstr(eng[k].szName, L"engtype_");
      et = et ? et + 8 : L"";
      for (t = 0; t < nt && wcsncmp(types[t], et, 31) != 0; t++) {}
      if (t == nt) {
        if (nt == 16) continue;
        wcsncpy(types[t], et, 31);
        types[t][31] = 0;
        sums[t] = 0;
        nt++;
      }
      sums[t] += eng[k].FmtValue.doubleValue;
    }
    if (eng) {
      double busiest = 0;
      for (int t = 0; t < nt; t++) if (sums[t] > busiest) busiest = sums[t];
      g->util = busiest > 100 ? 100 : busiest;
      g->hasUtil = 1;
    }
    for (DWORD k = 0; k < nd; k++)
      if (ll_valid(&ded[k]) && ll_same_adapter(ded[k].szName, g)) {
        g->dedUsed += (unsigned long long)ded[k].FmtValue.largeValue;
        g->hasMem = 1;
      }
    for (DWORD k = 0; k < ns; k++)
      if (ll_valid(&shr[k]) && ll_same_adapter(shr[k].szName, g)) {
        g->sharedUsed += (unsigned long long)shr[k].FmtValue.largeValue;
        g->hasMem = 1;
      }
  }
  free(eng);
  free(ded);
  free(shr);
  return n;
}
""".}

type NmGpu {.importc: "ll_gpu", nodecl.} = object
  name: array[128, Utf16Char]
  vendor: cuint
  dedicated: culonglong
  util: cdouble
  hasUtil: cint
  dedUsed, sharedUsed: culonglong
  hasMem: cint

proc ll_gpus(output: ptr NmGpu; max: cint): cint {.importc, nodecl.}

proc vendorName(id: cuint): string =
  case id
  of 0x10de: "NVIDIA"
  of 0x1002, 0x1022: "AMD"
  of 0x8086: "Intel"
  of 0x5143: "Qualcomm"
  else: ""

proc readGpus*(): seq[GpuReading] =
  var raw: array[8, NmGpu]
  let n = ll_gpus(addr raw[0], raw.len.cint)
  for i in 0 ..< n.int:
    let r = raw[i]
    var g = GpuReading(name: $cast[WideCString](unsafeAddr r.name[0]),
                       vendor: vendorName(r.vendor), utilization: -1, temperature: -1)
    if r.hasUtil != 0: g.utilization = r.util.float
    # Integrated GPUs get at most a small dedicated carve-out and use shared
    # system memory; discrete GPUs report their VRAM as dedicated memory.
    g.unified = r.dedicated.uint64 < 512'u64 * 1024 * 1024
    if g.unified:
      if r.hasMem != 0: g.memUsed = uint64(r.dedUsed + r.sharedUsed)
    else:
      g.memTotal = r.dedicated.uint64
      if r.hasMem != 0: g.memUsed = r.dedUsed.uint64
    result.add g
