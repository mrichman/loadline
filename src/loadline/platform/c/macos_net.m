/* macOS: what the Network panel shows besides traffic. Called from the probe
 * thread (netinfo.nim) only.
 *
 * Two of these talk to the internet, both to Cloudflare's public resolver
 * (1.1.1.1 / 2606:4700:4700::1111): the latency check opens and closes a TCP
 * connection, and the public address comes from its "trace" page, which
 * echoes the caller's address and country. Nothing about the user is sent. */
#import <Foundation/Foundation.h>
#import <SystemConfiguration/SystemConfiguration.h>
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

typedef struct {
  char bsd[16], name[128], mac[32], ip[64];
  int up;
} ll_net_if;

static void put(char *dst, size_t size, NSString *s) {
  strlcpy(dst, s.UTF8String ? s.UTF8String : "", size);
}

/* The interface that carries the default route. */
int ll_net_interface(ll_net_if *out) {
  memset(out, 0, sizeof *out);
  @autoreleasepool {
    SCDynamicStoreRef store = SCDynamicStoreCreate(NULL, CFSTR("network-panel"), NULL, NULL);
    if (!store) return 0;
    NSString *bsd = nil;
    for (NSString *key in @[ @"State:/Network/Global/IPv4", @"State:/Network/Global/IPv6" ]) {
      NSDictionary *d = [(id)SCDynamicStoreCopyValue(store, (CFStringRef)key) autorelease];
      if ([d isKindOfClass:NSDictionary.class]) bsd = d[@"PrimaryInterface"];
      if (bsd) break;
    }
    CFRelease(store);
    if (!bsd) return 0;
    put(out->bsd, sizeof out->bsd, bsd);

    /* The hardware address comes from here because getifaddrs hides it
     * (02:00:00:00:00:00). VPN tunnels aren't listed and have none. */
    NSArray *all = [(id)SCNetworkInterfaceCopyAll() autorelease];
    for (id i in all) {
      SCNetworkInterfaceRef ref = (SCNetworkInterfaceRef)i;
      if (![bsd isEqual:(id)SCNetworkInterfaceGetBSDName(ref)]) continue;
      put(out->name, sizeof out->name, (NSString *)SCNetworkInterfaceGetLocalizedDisplayName(ref));
      put(out->mac, sizeof out->mac, (NSString *)SCNetworkInterfaceGetHardwareAddressString(ref));
    }
  }

  struct ifaddrs *list = NULL;
  if (getifaddrs(&list) != 0) return 1;
  for (struct ifaddrs *a = list; a; a = a->ifa_next) {
    if (!a->ifa_addr || strcmp(a->ifa_name, out->bsd) != 0) continue;
    out->up = (a->ifa_flags & IFF_UP) && (a->ifa_flags & IFF_RUNNING);
    if (a->ifa_addr->sa_family == AF_INET) {
      inet_ntop(AF_INET, &((struct sockaddr_in *)a->ifa_addr)->sin_addr, out->ip, sizeof out->ip);
      break;
    }
    if (a->ifa_addr->sa_family == AF_INET6 && !out->ip[0]) {
      struct in6_addr *v6 = &((struct sockaddr_in6 *)a->ifa_addr)->sin6_addr;
      if (!IN6_IS_ADDR_LINKLOCAL(v6)) inet_ntop(AF_INET6, v6, out->ip, sizeof out->ip);
    }
  }
  freeifaddrs(list);
  return 1;
}

static double connect_ms(const struct sockaddr *addr, socklen_t len) {
  int fd = socket(addr->sa_family, SOCK_STREAM, 0);
  if (fd < 0) return -1;
  fcntl(fd, F_SETFL, O_NONBLOCK);
  fcntl(fd, F_SETFD, FD_CLOEXEC);
  uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
  int ok = connect(fd, addr, len) == 0;
  if (!ok && errno == EINPROGRESS) {
    struct pollfd p = {.fd = fd, .events = POLLOUT};
    int err = 0;
    socklen_t n = sizeof err;
    ok = poll(&p, 1, 1000) == 1 && getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &n) == 0 && err == 0;
  }
  double ms = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e6;
  close(fd);
  return ok ? ms : -1;
}

/* Milliseconds for one round trip, or -1 when offline. A TCP handshake rather
 * than a ping, because many networks drop pings. */
double ll_net_latency(void) {
  struct sockaddr_in v4 = {.sin_len = sizeof v4, .sin_family = AF_INET, .sin_port = htons(443)};
  inet_pton(AF_INET, "1.1.1.1", &v4.sin_addr);
  double ms = connect_ms((struct sockaddr *)&v4, sizeof v4);
  if (ms >= 0) return ms;
  struct sockaddr_in6 v6 = {.sin6_len = sizeof v6, .sin6_family = AF_INET6, .sin6_port = htons(443)};
  inet_pton(AF_INET6, "2606:4700:4700::1111", &v6.sin6_addr);
  return connect_ms((struct sockaddr *)&v6, sizeof v6);
}

/* ip and country ("US") as seen from outside, [0] over IPv4 and [1] over
 * IPv6; "" where there is no such connection. Takes up to 4 seconds. */
void ll_net_public(char ip[2][64], char country[2][8]) {
  memset(ip, 0, 2 * 64);
  memset(country, 0, 2 * 8);
  @autoreleasepool {
    NSURLSessionConfiguration *cfg = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    cfg.timeoutIntervalForResource = 4;
    cfg.HTTPAdditionalHeaders = @{@"User-Agent" : @"network-monitor"};
    NSURLSession *session = [NSURLSession sessionWithConfiguration:cfg];
    NSArray *hosts = @[ @"1.1.1.1", @"[2606:4700:4700::1111]" ];
    NSMutableDictionary *pages = [NSMutableDictionary dictionary];
    dispatch_group_t group = dispatch_group_create();
    for (NSString *host in hosts) {
      dispatch_group_enter(group);
      NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://%@/cdn-cgi/trace", host]];
      [[session dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
        if (!e && data && ((NSHTTPURLResponse *)r).statusCode == 200) {
          NSString *text = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
          if (text) @synchronized(pages) { pages[host] = text; }
        }
        dispatch_group_leave(group);
      }] resume];
    }
    dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    [session invalidateAndCancel];
    @synchronized(pages) {
      for (int i = 0; i < 2; i++)
        for (NSString *line in [pages[hosts[i]] componentsSeparatedByString:@"\n"]) {
          if ([line hasPrefix:@"ip="]) put(ip[i], 64, [line substringFromIndex:3]);
          if ([line hasPrefix:@"loc="]) put(country[i], 8, [line substringFromIndex:4]);
        }
    }
    dispatch_release(group);
  }
}
