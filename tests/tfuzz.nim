## Random and damaged data for everything that decodes what the OS returns.
## Nothing may crash, hang or read out of bounds: `nimble safety` runs this
## with AddressSanitizer and without Nim's own checks, so the C code has to be
## right by itself. The seed is fixed, so a failure can be repeated;
## LOADLINE_FUZZ_SEED and LOADLINE_FUZZ_ROUNDS change it.

import std/[options, os, random, strutils, unittest]
import ../src/loadline/[cmdline, netinfo, ports, procname, serve]
import ../src/loadline/platform/[linux_cpu, linux_proc, windows_cpu, windows_gpu]
when defined(macosx): import ../src/loadline/platform/[macos_cpu, macos_net]

let
  seed = parseInt(getEnv("LOADLINE_FUZZ_SEED", "20261227"))
  rounds = parseInt(getEnv("LOADLINE_FUZZ_ROUNDS", "20000"))
var rng = initRand(seed)

proc noise(maxLen: int): string =
  result = newString(rng.rand(maxLen))
  for c in result.mitems: c = char(rng.rand(255))

proc damaged(sample: string): string =
  ## A valid input with a few bytes changed, removed, repeated or cut off.
  const nasty = ["", "-", "0", "-1", "99999999999999999999999", "\0", "\n", ")", "(", ",", ":", ".", "\xFF", " "]
  result = sample
  for _ in 0 .. rng.rand(4):
    if result.len == 0: return
    let at = rng.rand(result.high)
    case rng.rand(4)
    of 0: result[at] = char(rng.rand(255))
    of 1: result = result[0 ..< at]
    of 2: result = result[0 ..< at] & rng.sample(nasty) & result[at .. ^1]
    of 3: result = result[0 ..< at] & result[min(result.len, at + rng.rand(8)) .. ^1]
    else: result = result[0 .. at] & result[at .. ^1]

template bytes(s: string): untyped = s.toOpenArrayByte(0, s.high)

template fuzz(sample: string; decode: untyped) =
  ## Runs `decode` on `input`: the sample itself, damaged copies and noise.
  block:
    var input {.inject.} = sample
    decode
    for i in 0 ..< rounds:
      input = if i mod 4 == 0: noise(400) else: damaged(sample)
      decode

suite "damaged input (seed " & $seed & ")":
  test "Linux /proc files":
    fuzz "1234 (a) name) S 1 1234 1234 0 -1 4194560 100 0 0 0 12 34 0 0 20 0 5 0 98765 1000000 250 184467":
      let s = parseStat(input)
      if s.isSome: check s.get.name.len <= input.len
    fuzz "rchar: 1\nwchar: 2\nread_bytes: 4096\nwrite_bytes: 512\n": discard parseIo(input)
    fuzz "Name:\tx\nUid:\t1000\t1000\nGid:\t5\n": discard input.fieldAfter("Uid:")
    fuzz "0-3,8,10-11": check parseCpuList(input).len < 1_000_000

  test "Linux socket tables":
    fuzz "  0: 0100007F:1F90 0200007F:C350 0A 00000000:00000000 00:00000000 00000000  1000 0 12345 1 0":
      let (_, s) = parseSocket(input, "TCP")
      check s.port in 0 .. 65535 and s.remotePort in 0 .. 65535
    fuzz "  1: 00000000000000000000000001000000:14E9 " & "0".repeat(32) & ":0000 07 0:0 0:0 0 0 0 999 2 0":
      discard parseSocket(input, "UDP")

  test "macOS command lines":
    when defined(macosx):
      fuzz "\x02\0\0\0/bin/x\0\0\0\0x\0-v\0SECRET=1\0":
        check parseProcArgs(input).len <= input.len
    fuzz "caf\xC3\xA9 \xE2\x80\xA6": check validUtf8(input).len == input.len

  test "Windows CPU records and counter names":
    var core = newString(96)
    core[4] = char(48)
    core[32] = char(3)
    core[52] = char(48)
    core[57] = char(1)
    core[80] = char(12)
    fuzz core: check parseCoreKinds(input.bytes).len <= 64
    fuzz "pid_1_luid_0x00000000_0x0000C2E1_phys_0_eng_3_engtype_3D":
      discard busiestEngine([(input, 5.0)], luidOf(input))
    fuzz "0,17": discard cpuOf(input)

  when defined(macosx):
    test "macOS sensors and replies":
      fuzz "\x00\x2F\x0D\x00\x10\x03\x00\x00\x40\x9C\x00\x00\x20\x03\x00\x00":
        check parseDvfs(input.bytes).len <= input.len div 8
      fuzz "fl=1\nip=192.0.2.1\nloc=US\n": discard parseTrace(input)

  test "nettop, names and addresses":
    fuzz "time,bytes_in,bytes_out\nGoogle Chrome H.4344,123,456,\nmDNSResponder.1,1,2,\n":
      discard parseNettop(input)
    fuzz "Google Chrome Helper (Rend": discard completeName(input, 15, "/x/" & input & "erer)")
    fuzz "127.0.0.1:9100":
      try: discard parseAddress(input)
      except ValueError: discard
    fuzz "\x7F\0\0\x01":
      if input.len in [4, 16]: discard shownAddress(input.bytes)
