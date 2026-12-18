/* Apple Silicon CPU details for Loadline (no root needed).
 *
 *  - core kinds: IODeviceTree:/cpus/<cpu> "cluster-type" ("E"/"P") by "logical-cpu-id"
 *  - frequency:  IOReport "CPU Stats"/"CPU Core Performance States" residencies, weighted
 *                by the DVFS tables in IODeviceTree:/arm-io/pmgr (voltage-states1/5-sram)
 *  - temperature: IOHID thermal sensors named "PMU tdie*" (CPU die), averaged
 *
 * IOReport and the IOHIDEventSystemClient calls are private but stable APIs used by
 * powermetrics-style tools; every step fails soft (Intel Macs get nothing). */
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <string.h>
#include <pthread.h>

typedef struct IOReportSubscription *IOReportSubscriptionRef;
extern CFDictionaryRef IOReportCopyChannelsInGroup(CFStringRef, CFStringRef, uint64_t, uint64_t, uint64_t);
extern IOReportSubscriptionRef IOReportCreateSubscription(void *, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef);
extern CFDictionaryRef IOReportCreateSamples(IOReportSubscriptionRef, CFMutableDictionaryRef, CFTypeRef);
extern CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef, CFDictionaryRef, CFTypeRef);
extern CFStringRef IOReportChannelGetChannelName(CFDictionaryRef);
extern int IOReportStateGetCount(CFDictionaryRef);
extern CFStringRef IOReportStateGetNameForIndex(CFDictionaryRef, int);
extern int64_t IOReportStateGetResidency(CFDictionaryRef, int);

typedef struct __IOHIDEventSystemClient *IOHIDEventSystemClientRef;
typedef struct __IOHIDServiceClient *IOHIDServiceClientRef;
typedef struct __IOHIDEvent *IOHIDEventRef;
extern IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef);
extern int IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef, CFDictionaryRef);
extern CFArrayRef IOHIDEventSystemClientCopyServices(IOHIDEventSystemClientRef);
extern CFTypeRef IOHIDServiceClientCopyProperty(IOHIDServiceClientRef, CFStringRef);
extern IOHIDEventRef IOHIDServiceClientCopyEvent(IOHIDServiceClientRef, int64_t, int32_t, int64_t);
extern double IOHIDEventGetFloatValue(IOHIDEventRef, int32_t);

#define LL_MAX_CPUS 256
#define LL_MAX_STATES 64
static char ll_kind[LL_MAX_CPUS];      /* 'E', 'P' or 0, by logical cpu id */
static int ll_ncpu;
static double ll_freq_e[LL_MAX_STATES], ll_freq_p[LL_MAX_STATES];  /* MHz */
static int ll_nfreq_e, ll_nfreq_p;
static IOReportSubscriptionRef ll_sub;
static CFMutableDictionaryRef ll_subch;
static CFDictionaryRef ll_prev;
static CFMutableArrayRef ll_temp_sensors;   /* IOHIDServiceClientRef of CPU die sensors */

static CFDataRef ll_data_prop(io_registry_entry_t e, const char *key) {
  CFStringRef k = CFStringCreateWithCString(NULL, key, kCFStringEncodingUTF8);
  CFTypeRef v = IORegistryEntryCreateCFProperty(e, k, NULL, 0);
  CFRelease(k);
  if (v && CFGetTypeID(v) != CFDataGetTypeID()) { CFRelease(v); v = NULL; }
  return (CFDataRef)v;
}

/* integer property stored as a CFNumber or as little-endian CFData; -1 if absent */
static long long ll_int_prop(io_registry_entry_t e, const char *key) {
  CFStringRef k = CFStringCreateWithCString(NULL, key, kCFStringEncodingUTF8);
  CFTypeRef v = IORegistryEntryCreateCFProperty(e, k, NULL, 0);
  long long r = -1;
  CFRelease(k);
  if (!v) return -1;
  if (CFGetTypeID(v) == CFNumberGetTypeID()) {
    CFNumberGetValue((CFNumberRef)v, kCFNumberLongLongType, &r);
  } else if (CFGetTypeID(v) == CFDataGetTypeID() && CFDataGetLength((CFDataRef)v) >= 4) {
    uint32_t n; memcpy(&n, CFDataGetBytePtr((CFDataRef)v), 4); r = n;
  }
  CFRelease(v);
  return r;
}

static void ll_read_kinds(void) {
  io_registry_entry_t cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus");
  io_iterator_t it;
  if (!cpus) return;
  if (IORegistryEntryGetChildIterator(cpus, kIODeviceTreePlane, &it) == KERN_SUCCESS) {
    io_registry_entry_t c;
    while ((c = IOIteratorNext(it))) {
      long long n = ll_int_prop(c, "logical-cpu-id");
      CFDataRef ct = ll_data_prop(c, "cluster-type");
      if (n >= 0 && n < LL_MAX_CPUS && ct && CFDataGetLength(ct) >= 1) {
        char k = (char)CFDataGetBytePtr(ct)[0];
        if (k == 'E' || k == 'P') {
          ll_kind[n] = k;
          if ((int)n + 1 > ll_ncpu) ll_ncpu = (int)n + 1;
        }
      }
      if (ct) CFRelease(ct);
      IOObjectRelease(c);
    }
    IOObjectRelease(it);
  }
  IOObjectRelease(cpus);
}

static int ll_read_dvfs(io_registry_entry_t pmgr, const char *key, double *out) {
  CFDataRef d = ll_data_prop(pmgr, key);
  int n = 0;
  if (!d) return 0;
  const uint8_t *p = CFDataGetBytePtr(d);
  CFIndex len = CFDataGetLength(d);
  for (CFIndex off = 0; off + 8 <= len && n < LL_MAX_STATES; off += 8) {
    uint32_t f; memcpy(&f, p + off, 4);
    /* M1-M3 store Hz, M4 and later kHz */
    double mhz = f > 100000000u ? f / 1e6 : f / 1e3;
    if (mhz > 0) out[n++] = mhz;
  }
  CFRelease(d);
  return n;
}

static void ll_init_temp(void) {
  IOHIDEventSystemClientRef cl = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
  if (!cl) return;
  int page = 0xff00, usage = 5;   /* AppleVendor / TemperatureSensor */
  CFNumberRef p = CFNumberCreate(NULL, kCFNumberIntType, &page);
  CFNumberRef u = CFNumberCreate(NULL, kCFNumberIntType, &usage);
  const void *keys[] = {CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage")}, *vals[] = {p, u};
  CFDictionaryRef m = CFDictionaryCreate(NULL, keys, vals, 2, &kCFTypeDictionaryKeyCallBacks,
                                         &kCFTypeDictionaryValueCallBacks);
  IOHIDEventSystemClientSetMatching(cl, m);
  CFRelease(m); CFRelease(p); CFRelease(u);
  CFArrayRef svcs = IOHIDEventSystemClientCopyServices(cl);
  ll_temp_sensors = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
  for (CFIndex i = 0; svcs && i < CFArrayGetCount(svcs); i++) {
    IOHIDServiceClientRef s = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(svcs, i);
    CFTypeRef name = IOHIDServiceClientCopyProperty(s, CFSTR("Product"));
    char buf[128] = "";
    if (name && CFGetTypeID(name) == CFStringGetTypeID())
      CFStringGetCString(name, buf, sizeof buf, kCFStringEncodingUTF8);
    if (name) CFRelease(name);
    /* "PMU tdie<n>": CPU die sensors on M1-M4. M1 also has "pACC/eACC MTR Temp Sensor<n>". */
    if (strncmp(buf, "PMU tdie", 8) == 0 || strstr(buf, "ACC MTR Temp"))
      CFArrayAppendValue(ll_temp_sensors, s);
  }
  if (svcs) CFRelease(svcs);
  /* the client owns the service objects: keep it alive for the process lifetime */
}

/* once per process; the UI thread (system info) and the sampler thread may race to it */
static void ll_cpu_init_once(void) {
  ll_read_kinds();
  io_registry_entry_t pmgr = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/arm-io/pmgr");
  if (pmgr) {
    ll_nfreq_e = ll_read_dvfs(pmgr, "voltage-states1-sram", ll_freq_e);
    ll_nfreq_p = ll_read_dvfs(pmgr, "voltage-states5-sram", ll_freq_p);
    IOObjectRelease(pmgr);
  }
  if (ll_ncpu > 0 && (ll_nfreq_e || ll_nfreq_p)) {
    CFDictionaryRef ch = IOReportCopyChannelsInGroup(CFSTR("CPU Stats"),
                                                     CFSTR("CPU Core Performance States"), 0, 0, 0);
    if (ch) {
      ll_subch = CFDictionaryCreateMutableCopy(NULL, 0, ch);
      CFRelease(ch);
      CFMutableDictionaryRef sub = NULL;
      ll_sub = IOReportCreateSubscription(NULL, ll_subch, &sub, 0, NULL);
      if (ll_sub) { CFRelease(ll_subch); ll_subch = sub; }
    }
  }
  ll_init_temp();
}

static pthread_once_t ll_once = PTHREAD_ONCE_INIT;
static void ll_cpu_init(void) { pthread_once(&ll_once, ll_cpu_init_once); }

/* Writes one 'E'/'P'/0 per logical CPU; returns the CPU count (0 = not hybrid/unknown). */
int ll_core_kinds(char *out, int max) {
  ll_cpu_init();
  int n = ll_ncpu < max ? ll_ncpu : max;
  memcpy(out, ll_kind, n);
  return n;
}

/* Average active frequency (MHz) of each logical CPU since the previous call; -1 when the
   core was idle the whole time or on the first call. Returns the CPU count, 0 if unsupported. */
int ll_cpu_freqs(double *out, int max) {
  ll_cpu_init();
  if (!ll_sub) return 0;
  CFDictionaryRef cur = IOReportCreateSamples(ll_sub, ll_subch, NULL);
  if (!cur) return 0;
  int n = ll_ncpu < max ? ll_ncpu : max;
  for (int i = 0; i < n; i++) out[i] = -1;
  if (ll_prev) {
    CFDictionaryRef d = IOReportCreateSamplesDelta(ll_prev, cur, NULL);
    CFArrayRef arr = d ? CFDictionaryGetValue(d, CFSTR("IOReportChannels")) : NULL;
    int seen_e = 0, seen_p = 0;
    for (CFIndex i = 0; arr && i < CFArrayGetCount(arr); i++) {
      CFDictionaryRef c = CFArrayGetValueAtIndex(arr, i);
      char name[64] = "";
      CFStringRef cn = IOReportChannelGetChannelName(c);
      if (cn) CFStringGetCString(cn, name, sizeof name, kCFStringEncodingUTF8);
      /* per-core channels are "ECPU<cluster><core>0" / "PCPU<cluster><core>0", listed in
         logical-cpu order within each kind; cluster totals ("ECPU", "PCPU1") are skipped */
      char kind = name[0];
      if ((kind != 'E' && kind != 'P') || strncmp(name + 1, "CPU", 3) != 0 || strlen(name) < 7) continue;
      const double *tbl = kind == 'E' ? ll_freq_e : ll_freq_p;
      int ntbl = kind == 'E' ? ll_nfreq_e : ll_nfreq_p;
      int nth = kind == 'E' ? seen_e++ : seen_p++;
      int cpu = -1;
      for (int k = 0, m = 0; k < ll_ncpu; k++)
        if (ll_kind[k] == kind && m++ == nth) { cpu = k; break; }
      if (cpu < 0 || cpu >= n || ntbl == 0) continue;
      int states = IOReportStateGetCount(c), first = 0;
      /* leading DOWN/IDLE/OFF states, then one state per DVFS table entry */
      while (first < states) {
        char sn[32] = "";
        CFStringRef s = IOReportStateGetNameForIndex(c, first);
        if (s) CFStringGetCString(s, sn, sizeof sn, kCFStringEncodingUTF8);
        if (strcmp(sn, "DOWN") && strcmp(sn, "IDLE") && strcmp(sn, "OFF")) break;
        first++;
      }
      double sum = 0, active = 0;
      for (int j = first; j < states; j++) {
        int64_t r = IOReportStateGetResidency(c, j);
        int idx = j - first < ntbl ? j - first : ntbl - 1;
        sum += (double)r * tbl[idx];
        active += (double)r;
      }
      if (active > 0) out[cpu] = sum / active;
    }
    if (d) CFRelease(d);
    CFRelease(ll_prev);
  }
  ll_prev = cur;
  return n;
}

/* CPU die temperature in °C (mean of the die sensors), or -1. */
double ll_cpu_temp(void) {
  ll_cpu_init();
  double sum = 0; int n = 0;
  for (CFIndex i = 0; ll_temp_sensors && i < CFArrayGetCount(ll_temp_sensors); i++) {
    IOHIDServiceClientRef s = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(ll_temp_sensors, i);
    IOHIDEventRef e = IOHIDServiceClientCopyEvent(s, 15 /* temperature */, 0, 0);
    if (!e) continue;
    double t = IOHIDEventGetFloatValue(e, 15 << 16);
    CFRelease(e);
    if (t > 0 && t < 150) { sum += t; n++; }   /* some sensors report garbage when gated */
  }
  return n ? sum / n : -1;
}
