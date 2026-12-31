## What the menus and the tray icon of every OS share.

when defined(nimony):
  {.feature: "v2".}

type
  MenuCommand* = enum
    ## The number is also the menu item's ID (Windows) or tag (macOS).
    mcNone, mcSettings, mcQuit, mcPause, mcThemeSystem, mcThemeLight, mcThemeDark,
    mcInterval500, mcInterval1000, mcInterval2000, mcInterval5000, mcFind, mcAbout,
    mcShow,  ## tray only: show the window
    mcAdmin  ## relaunch as administrator

  CommandHandler* = proc (cmd: MenuCommand)

  AboutInfo* = object
    name*, version*, comments*, copyright*, license*: string
    iconPng*: string   ## PNG bytes
    offerAdmin*: bool  ## has the command to relaunch as administrator

const
  themeCommands* = mcThemeSystem .. mcThemeDark
  intervalCommands* = mcInterval500 .. mcInterval5000

proc toCommand*(id: int): MenuCommand =
  ## mcNone for an ID that isn't one of ours.
  if id in ord(MenuCommand.low) .. ord(MenuCommand.high): MenuCommand(id) else: mcNone

proc themeCommand*(theme: string): MenuCommand =
  case theme
  of "light": mcThemeLight
  of "dark": mcThemeDark
  else: mcThemeSystem

proc intervalCommand*(ms: int): MenuCommand =
  if ms <= 500: mcInterval500
  elif ms <= 1000: mcInterval1000
  elif ms <= 2000: mcInterval2000
  else: mcInterval5000
