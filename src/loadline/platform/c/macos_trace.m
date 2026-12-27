/* macOS: fetches Cloudflare's "trace" page for macos_net.nim, over IPv4 and
 * IPv6 at the same time. NSURLSession is used for its TLS. */
#import <Foundation/Foundation.h>

/* pages[0] over IPv4, pages[1] over IPv6; "" where there is no such
 * connection. Takes up to 5 seconds. */
void ll_net_trace(char pages[2][1024]) {
  memset(pages, 0, 2 * 1024);
  @autoreleasepool {
    NSURLSessionConfiguration *cfg = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    cfg.timeoutIntervalForResource = 4;
    cfg.HTTPAdditionalHeaders = @{@"User-Agent" : @"network-monitor"};
    NSURLSession *session = [NSURLSession sessionWithConfiguration:cfg];
    NSArray *hosts = @[ @"1.1.1.1", @"[2606:4700:4700::1111]" ];
    NSMutableDictionary *found = [NSMutableDictionary dictionary];
    dispatch_group_t group = dispatch_group_create();
    for (NSString *host in hosts) {
      dispatch_group_enter(group);
      NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://%@/cdn-cgi/trace", host]];
      [[session dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
        if (!e && data && ((NSHTTPURLResponse *)r).statusCode == 200)
          @synchronized(found) { found[host] = data; }
        dispatch_group_leave(group);
      }] resume];
    }
    dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    [session invalidateAndCancel];
    @synchronized(found) {
      for (int i = 0; i < 2; i++) {
        NSData *data = found[hosts[i]];
        [data getBytes:pages[i] length:MIN(data.length, (NSUInteger)1023)];
      }
    }
    dispatch_release(group);
  }
}
