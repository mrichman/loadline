/* macOS: activity and health of the drive that holds the startup volume, and
 * the free space Finder shows. Called from one thread at a time.
 *
 * - Bytes read and written since boot: "Statistics" of the drive's
 *   IOBlockStorageDriver, found by walking up the IORegistry from the volume.
 * - Temperature and wear: the NVMe SMART log, through IOKit's public
 *   NVMeSMARTLib plug-in. No root needed. SATA drives and virtual machines
 *   don't have it. */
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOBSD.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/storage/IOBlockStorageDriver.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>
#include <stdint.h>
#include <string.h>
#include <sys/mount.h>

static io_service_t ll_driver, ll_smart; /* 0 when there is none */

static void find_drive(void) {
  static int done;
  if (done) return;
  done = 1;
  struct statfs fs;
  if (statfs("/", &fs) != 0 || strncmp(fs.f_mntfromname, "/dev/", 5) != 0) return;
  io_service_t s = IOServiceGetMatchingService(0, IOBSDNameMatching(0, 0, fs.f_mntfromname + 5));
  while (s) {
    if (!ll_driver && IOObjectConformsTo(s, kIOBlockStorageDriverClass)) {
      ll_driver = s;
      IOObjectRetain(s);
    }
    CFTypeRef cap = IORegistryEntryCreateCFProperty(s, CFSTR(kIOPropertyNVMeSMARTCapableKey), 0, 0);
    if (cap) {
      CFRelease(cap);
      ll_smart = s; /* keeps the reference */
      return;
    }
    io_registry_entry_t up = 0;
    if (IORegistryEntryGetParentEntry(s, kIOServicePlane, &up) != KERN_SUCCESS) up = 0;
    IOObjectRelease(s);
    s = up;
  }
}

static uint64_t dict_u64(CFDictionaryRef d, CFStringRef key) {
  CFTypeRef v = CFDictionaryGetValue(d, key);
  int64_t n = 0;
  if (v && CFGetTypeID(v) == CFNumberGetTypeID()) CFNumberGetValue(v, kCFNumberSInt64Type, &n);
  return n > 0 ? (uint64_t)n : 0;
}

int ll_drive_io(uint64_t *bytes_read, uint64_t *bytes_written) {
  find_drive();
  if (!ll_driver) return 0;
  CFTypeRef st = IORegistryEntryCreateCFProperty(ll_driver, CFSTR(kIOBlockStorageDriverStatisticsKey), 0, 0);
  if (!st) return 0;
  int ok = CFGetTypeID(st) == CFDictionaryGetTypeID();
  if (ok) {
    *bytes_read = dict_u64(st, CFSTR(kIOBlockStorageDriverStatisticsBytesReadKey));
    *bytes_written = dict_u64(st, CFSTR(kIOBlockStorageDriverStatisticsBytesWrittenKey));
  }
  CFRelease(st);
  return ok;
}

/* temp: °C. used: percent of the rated endurance used up; can pass 100. */
int ll_drive_smart(double *temp, double *used) {
  find_drive();
  if (!ll_smart) return 0;
  IOCFPlugInInterface **plugin = NULL;
  SInt32 score = 0;
  if (IOCreatePlugInInterfaceForService(ll_smart, kIONVMeSMARTUserClientTypeID,
                                        kIOCFPlugInInterfaceID, &plugin, &score) != KERN_SUCCESS ||
      !plugin)
    return 0;
  int ok = 0;
  IONVMeSMARTInterface **smart = NULL;
  (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID), (LPVOID *)&smart);
  if (smart) {
    NVMeSMARTData d;
    memset(&d, 0, sizeof d);
    if ((*smart)->SMARTReadData(smart, &d) == kIOReturnSuccess && d.TEMPERATURE > 0) {
      *temp = d.TEMPERATURE - 273.15; /* the log has kelvins */
      *used = d.PERCENTAGE_USED;
      ok = 1;
    }
    (*smart)->Release(smart);
  }
  IODestroyPlugInInterface(plugin);
  return ok;
}

/* Free space with what macOS would purge on demand (caches, local snapshots)
 * counted as free, like Finder; 0 when the volume doesn't say. Asks another
 * process, so not for every sample. */
uint64_t ll_volume_available(const char *mount) {
  CFURLRef url = CFURLCreateFromFileSystemRepresentation(0, (const UInt8 *)mount,
                                                         (CFIndex)strlen(mount), true);
  if (!url) return 0;
  CFTypeRef v = NULL;
  int64_t n = 0;
  if (CFURLCopyResourcePropertyForKey(url, kCFURLVolumeAvailableCapacityForImportantUsageKey, &v, NULL) && v) {
    if (CFGetTypeID(v) == CFNumberGetTypeID()) CFNumberGetValue(v, kCFNumberSInt64Type, &n);
    CFRelease(v);
  }
  CFRelease(url);
  return n > 0 ? (uint64_t)n : 0;
}
