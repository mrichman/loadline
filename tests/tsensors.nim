## Decoding of what the sensors return, with made-up data, so it doesn't depend
## on the hardware the tests run on.

import std/unittest
import ../src/loadline/types
import ../src/loadline/platform/[windows_cpu, windows_gpu]

suite "windows counters":
  const
    a = "pid_1234_luid_0x00000000_0x0000C2E1_phys_0_eng_3_engtype_3D"
    b = "pid_99_luid_0x00000000_0x0000C2E1_phys_0_eng_3_engtype_3D"
    video = "pid_99_luid_0x00000000_0x0000C2E1_phys_0_eng_5_engtype_VideoDecode"
    other = "pid_99_luid_0x00000001_0x0000C2E1_phys_0_eng_0_engtype_3D"
    memory = "luid_0xFFFFFFFF_0x0000C2E1_phys_0"

  test "adapter of a GPU counter":
    check luidOf(a) == (0, 0xC2E1)
    check luidOf(other) == (1, 0xC2E1)
    check luidOf(memory) == (-1, 0xC2E1)   # the high half is signed
    check luidOf("_Total") == (-1, -1)
    check luidOf("luid_0xZZ_0x1") == (-1, -1)

  test "GPU load is the busiest engine type, summed over processes":
    let engines = {a: 30.0, b: 12.5, video: 40.0, other: 90.0}
    check busiestEngine(engines, (0, 0xC2E1)) == 42.5
    check busiestEngine(engines, (1, 0xC2E1)) == 90.0
    check busiestEngine(engines, (2, 0)) == 0.0
    check busiestEngine({a: 80.0, b: 60.0}, (0, 0xC2E1)) == 100.0

  test "logical CPU of a counter":
    check cpuOf("0,0") == 0
    check cpuOf("0,17") == 17
    for total in ["_Total", "0,_Total", "1,3", ""]: check cpuOf(total) == -1

suite "windows core kinds":
  proc core(class: byte; mask: uint; group = 0'u16): seq[byte] =
    result = newSeq[byte](48)
    result[4] = 48                                     # Size
    result[9] = class                                  # EfficiencyClass
    copyMem(addr result[32], unsafeAddr mask, sizeof(mask))
    copyMem(addr result[32 + sizeof(mask)], unsafeAddr group, sizeof(group))

  test "the lowest class is efficiency, and both threads of a core count":
    check parseCoreKinds(core(1, 0b0011) & core(0, 0b0100) & core(0, 0b1000)) ==
      @[ckPerformance, ckPerformance, ckEfficiency, ckEfficiency]

  test "nothing to tell apart when all cores are alike":
    check parseCoreKinds(core(0, 1) & core(0, 2)).len == 0
    check parseCoreKinds(newSeq[byte]()).len == 0

  test "other processor groups and cut-off records are left out":
    check parseCoreKinds(core(1, 1) & core(0, 2) & core(0, 1, group = 1)) ==
      @[ckPerformance, ckEfficiency]
    check parseCoreKinds(core(1, 1) & core(0, 2) & core(0, 4)[0 ..< 20]) ==
      @[ckPerformance, ckEfficiency]

when defined(macosx):
  import ../src/loadline/platform/[corefoundation, iokit, macos_cpu, macos_net, objc]

  suite "macos clock speed":
    proc u32(n: uint32): seq[byte] =
      for i in 0 .. 3: result.add byte(n shr (8 * i) and 0xff)

    test "performance state tables, in Hz or kHz":
      check parseDvfs(u32(600_000_000) & u32(700) & u32(3_204_000_000'u32) & u32(1100)) ==
        @[600.0, 3204.0]
      check parseDvfs(u32(1_020_000) & u32(700) & u32(0) & u32(0)) == @[1020.0]
      check parseDvfs(u32(1_020_000)).len == 0

    test "mean over the time a core was running":
      let table = [1000.0, 2000.0]
      check activeMHz([("IDLE", 500'i64), ("V0P1", 100'i64), ("V1P0", 300'i64)], table) == 1750.0
      check activeMHz([("DOWN", 5'i64), ("IDLE", 5'i64), ("V0P1", 0'i64)], table) == -1.0
      check activeMHz([("V0P1", 0'i64), ("V1P0", 1'i64), ("V2P0", 1'i64)], table) == 2000.0
      check activeMHz([("V0P1", 1'i64)], []) == -1.0

  suite "macos system objects":
    test "values survive the trip through CoreFoundation":
      let d = cfDict({"name": cf"Größe", "n": cf(-7)})
      check d["name"].str == "Größe"
      check d["n"].integer == -7
      check d["missing"].isNil
      check d["missing"].str == "" and d["missing"].integer == -1
      check d["name"].integer == -1 and d["n"].str == "" and d["n"]["x"].isNil

    test "copies share the object and outlive the original":
      var copy: CF
      block:
        let original = cfDict({"k": cf"v"})
        copy = original
        check copy.raw == original.raw
      check copy["k"].str == "v"
      var entry: IoEntry
      for e in services("IOPlatformExpertDevice"): entry = e
      check not entry.isNil
      check entry["IOPlatformUUID"].str.len > 0

    test "Objective-C calls":
      autoreleasePool:
        check nsString("Größe").send(int, "length") == 5
        check nsString("a").send(bool, "isEqualToString:", nsString("a"))

  suite "macos network":
    test "public address from the trace page":
      let ip = parseTrace("fl=1\nh=1.1.1.1\nip=203.0.113.7\nts=1.2\nloc=US\n")
      check ip == PublicIp(address: "203.0.113.7", country: "US")
      check parseTrace("").address == ""
