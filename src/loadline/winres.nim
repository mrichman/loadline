## Windows resources: the application icon, version information (Explorer's
## Properties ▸ Details) and the application manifest.
##
## The resource script is generated and compiled with `windres` at compile
## time, so every Windows build gets them, native or cross-compiled, without a
## separate build step. Importing this module on other OSes does nothing.
##
## The icon uses resource ID 32512 (`IDI_APPLICATION`): webview loads that ID
## from the executable for its window class, so the same icon also appears in
## the title bar, taskbar and Alt+Tab.
##
## Override the resource compiler with `-d:windres=/path/to/windres`.

{.used.}   # imported for its side effect (the linked resources)

when defined(windows):
  import std/[compilesettings, os, strutils]
  import appinfo

  const
    windres {.strdefine.} = ""
    assetsDir = currentSourcePath().replace('\\', '/').rsplit('/', 2)[0] & "/../assets"
    outDir = querySetting(nimcacheDir).replace('\\', '/')
    rcPath = outDir & "/loadline.rc"
    resPath = outDir & "/loadline_res.o"

  proc findWindres(): string {.compileTime.} =
    if windres.len > 0: return windres
    let prefix = case hostCPU   # target CPU when evaluated at compile time
      of "amd64": "x86_64-w64-mingw32-"
      of "arm64": "aarch64-w64-mingw32-"
      of "i386": "i686-w64-mingw32-"
      else: ""
    for cand in [prefix & "windres", "windres"]:
      if cand.len > 0 and gorgeEx(cand & " --version").exitCode == 0:
        return cand
    raise newException(OSError, "windres not found: install MinGW-w64 binutils " &
                                "or pass -d:windres=<path>")

  proc rcString(s: string): string =
    ## RC string literal: quotes are doubled, and non-ASCII text (©) is fine
    ## because the script is compiled as UTF-8 (code page 65001).
    "\"" & s.replace("\"", "\"\"") & "\""

  proc versionCommas(v: string): string =
    var parts = v.split('.')
    while parts.len < 4: parts.add "0"
    parts[0 .. 3].join(",")

  const rcSource = """
#pragma code_page(65001)
32512 ICON $1
1 24 $2

1 VERSIONINFO
FILEVERSION $3
PRODUCTVERSION $3
FILEOS 0x40004
FILETYPE 0x1
BEGIN
  BLOCK "StringFileInfo"
  BEGIN
    BLOCK "040904B0"
    BEGIN
      VALUE "CompanyName", $4
      VALUE "FileDescription", $5
      VALUE "FileVersion", $6
      VALUE "InternalName", "loadline"
      VALUE "LegalCopyright", $7
      VALUE "OriginalFilename", "loadline.exe"
      VALUE "ProductName", $8
      VALUE "ProductVersion", $6
    END
  END
  BLOCK "VarFileInfo"
  BEGIN
    VALUE "Translation", 0x409, 1200
  END
END
""" % [rcString(assetsDir & "/icon.ico"), rcString(assetsDir & "/loadline.exe.manifest"),
       versionCommas(AppVersion), rcString(AppAuthor), rcString(AppName & " – " & AppDescription),
       rcString(AppVersion), rcString(AppCopyright & ". " & AppLicense & " License."),
       rcString(AppName)]

  static:
    createDir(outDir)
    writeFile(rcPath, rcSource)
    let (output, code) = gorgeEx(findWindres() & " -O coff -c 65001 -i " & quoteShell(rcPath) &
                                 " -o " & quoteShell(resPath))
    if code != 0:
      raise newException(OSError, "windres failed:\n" & output)

  {.link: resPath.}
