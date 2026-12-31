## macOS: what the Network panel shows besides traffic. Called from the probe
## thread (netinfo.nim) only.
##
## Two of these talk to the internet, both to Cloudflare's public resolver
## (1.1.1.1 / 2606:4700:4700::1111): the latency check opens and closes a TCP
## connection, and the public address comes from its "trace" page, which
## echoes the caller's address and country. Nothing about the user is sent.
##
## The trace page is fetched with NSURLConnection: Nim's own HTTPS client
## needs OpenSSL, which macOS doesn't come with. It is deprecated in favor of
## NSURLSession, but that one only answers through Objective-C blocks.

when defined(nimony):
  {.feature: "v2".}

import std/[monotimes, strutils, times]
when defined(nimony): import nimony_posix as posix
else: import std/[nativesockets, net, posix]
import ../[compat, types]
import corefoundation, objc
when defined(nimony): import ../nimony_threads

{.passL: "-framework Foundation -framework SystemConfiguration".}

const
  resolver4 = "1.1.1.1"
  resolver6 = "2606:4700:4700::1111"
  traceUrls = ["https://" & resolver4 & "/cdn-cgi/trace",
               "https://[" & resolver6 & "]/cdn-cgi/trace"]
  scHeader = "<SystemConfiguration/SystemConfiguration.h>"

type
  Interface* = object
    bsdName*, name*, mac*, ip*: string
    up*: bool

  IfAddrs {.importc: "struct ifaddrs", header: "<ifaddrs.h>".} = object
    ifa_next: ptr IfAddrs
    ifa_name: cstring
    ifa_flags: cuint
    ifa_addr: ptr SockAddr

  Fetch = object
    second: bool              # which of `traceUrls`
    page: array[1024, char]   # zero-terminated; empty if it failed

var
  IFF_UP {.importc, header: "<net/if.h>".}: cuint
  IFF_RUNNING {.importc, header: "<net/if.h>".}: cuint

proc getifaddrs(list: ptr ptr IfAddrs): cint {.importc, header: "<ifaddrs.h>".}
proc freeifaddrs(list: ptr IfAddrs) {.importc, header: "<ifaddrs.h>".}
{.push importc, header: scHeader.}
proc SCDynamicStoreCreate(alloc: pointer; name: CFTypeRef; callback, context: pointer): CFTypeRef
proc SCDynamicStoreCopyValue(store, key: CFTypeRef): CFTypeRef
proc SCNetworkInterfaceCopyAll(): CFTypeRef
proc SCNetworkInterfaceGetBSDName(i: CFTypeRef): CFTypeRef
proc SCNetworkInterfaceGetLocalizedDisplayName(i: CFTypeRef): CFTypeRef
proc SCNetworkInterfaceGetHardwareAddressString(i: CFTypeRef): CFTypeRef
{.pop.}

proc defaultRoute(): string =
  ## The interface that carries the default route, such as "en0"; "" offline.
  let name = cf"network-panel"
  let store = owned SCDynamicStoreCreate(nil, name.raw, nil, nil)
  result = ""
  if store.isNil: return
  for version in ["IPv4", "IPv6"]:
    let key = cf("State:/Network/Global/" & version)
    result = owned(SCDynamicStoreCopyValue(store.raw, key.raw))["PrimaryInterface"].str
    if result.len > 0: return

proc text(a: ptr SockAddr): string =
  var buf {.noinit.}: array[64, char]
  let ip = if a.sa_family.cint == posix.AF_INET: cast[pointer](addr cast[ptr Sockaddr_in](a).sin_addr)
           else: cast[pointer](addr cast[ptr Sockaddr_in6](a).sin6_addr)
  if inet_ntop(a.sa_family.cint, ip, cast[cstring](addr buf[0]), sizeof(buf).int32) != nil:
    textAt(addr buf[0])
  else: ""

proc activeInterface*(): Interface =
  ## The interface in use; all empty when offline.
  result = Interface(bsdName: defaultRoute())
  if result.bsdName.len == 0: return

  # The hardware address comes from here because getifaddrs hides it
  # (02:00:00:00:00:00). VPN tunnels aren't listed and have none.
  for i in owned(SCNetworkInterfaceCopyAll()):
    if borrowed(SCNetworkInterfaceGetBSDName(i.raw)).str == result.bsdName:
      result.name = borrowed(SCNetworkInterfaceGetLocalizedDisplayName(i.raw)).str
      result.mac = borrowed(SCNetworkInterfaceGetHardwareAddressString(i.raw)).str

  var list: ptr IfAddrs = nil
  if getifaddrs(addr list) != 0: return
  defer: freeifaddrs(list)
  var a = list
  while a != nil:
    let entry = a
    a = a.ifa_next
    if entry.ifa_addr == nil or $entry.ifa_name != result.bsdName: continue
    result.up = (entry.ifa_flags and IFF_UP) != 0 and (entry.ifa_flags and IFF_RUNNING) != 0
    let family = entry.ifa_addr.sa_family.cint
    if family == posix.AF_INET:
      result.ip = entry.ifa_addr.text
      break
    if family == posix.AF_INET6 and result.ip.len == 0 and
       IN6_IS_ADDR_LINKLOCAL(addr cast[ptr Sockaddr_in6](entry.ifa_addr).sin6_addr) == 0:
      result.ip = entry.ifa_addr.text

proc connectMs(host: string): float =
  const timeout = 1000
  when defined(nimony):
    let start = getMonoTime()
    if canConnect(host, 443, timeout): (getMonoTime() - start).inNanoseconds.float / 1e6
    else: -1.0
  else:
    try:
      let socket = newSocket(if ':' in host: Domain.AF_INET6 else: Domain.AF_INET, buffered = false)
      defer: socket.close()
      let start = getMonoTime()
      socket.connect(host, Port(443), timeout = timeout)
      (getMonoTime() - start).inNanoseconds.float / 1e6
    except OSError, TimeoutError:
      -1.0

proc latency*(): float =
  ## Milliseconds for one round trip, or -1 when offline. A TCP handshake
  ## rather than a ping, because many networks drop pings.
  result = connectMs(resolver4)
  if result < 0: result = connectMs(resolver6)

proc parseTrace*(page: string): PublicIp =
  ## From the trace page's "key=value" lines.
  result = PublicIp()
  for line in page.splitLines:
    if line.startsWith("ip="): result.address = line[3 .. ^1]
    elif line.startsWith("loc="): result.country = line[4 .. ^1]

proc fetch(f: ptr Fetch) {.nimcall, gcsafe.} =
  const ignoreCache = 1'u   # NSURLRequestReloadIgnoringLocalCacheData
  autoreleasePool:
    let url = objcClass("NSURL").get("URLWithString:", nsString(traceUrls[ord(f.second)]))
    let request = objcClass("NSMutableURLRequest").get(
      "requestWithURL:cachePolicy:timeoutInterval:", url, ignoreCache, 4.0)
    request.call("setHTTPShouldHandleCookies:", false)
    request.call("setValue:forHTTPHeaderField:", nsString"network-monitor", nsString"User-Agent")
    var response = nilId
    let data = objcClass("NSURLConnection").get(
      "sendSynchronousRequest:returningResponse:error:", request, addr response, pointer(nil))
    if not data.isNil and response.send(int, "statusCode") == 200:
      data.call("getBytes:length:", pointer(addr f.page[0]), uint(f.page.len - 1))

proc publicAddresses*(): seq[PublicIp] =
  ## As seen from outside, over IPv4 and then IPv6, leaving out what there is
  ## no connection for. Takes about 4 seconds at most.
  result = @[]
  var fetches = default(array[2, Fetch])
  var threads = default(array[2, Thread[ptr Fetch]])
  for i in 0 .. 1:
    fetches[i].second = i == 1
    createThread(threads[i], fetch, addr fetches[i])
  for i in 0 .. 1:
    joinThread(threads[i])
    let ip = parseTrace(textAt(addr fetches[i].page[0]))
    if ip.address.len > 0: result.add ip
