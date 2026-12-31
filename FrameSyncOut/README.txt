FrameSync Output
For MacBook Pro, Mac Studio and Mac Pro. Build on the Mac that will run it.

BUILD (Apple Command Line Tools, macOS 12.3+)
  bash Build.command

The script writes "FrameSync Output.app". Launch that bundle so Screen
Recording permission sticks to the app rather than Terminal. Set
CODESIGN_IDENTITY to a signing identity, or leave it unset for ad-hoc signing.

VERIFY VIRTUAL CANVAS (optional, no external outputs needed)
  "FrameSync Output.app/Contents/MacOS/FrameSyncOut" --selftest

RUN
  open "FrameSync Output.app"
  FrameSyncOut --list
  FrameSyncOut --use 3,4,5
  FrameSyncOut --layout 2:0,0,1920,1080;3:1920,0,1920,1080
  FrameSyncOut --row
  FrameSyncOut --fps 59.94
  FrameSyncOut config.json

  Connect outputs as extended displays and set their resolutions first.
  Allow Screen Recording for FrameSync Output if asked, then run again.
  Play your program full screen on "FrameSync Canvas".
  Quit from SYNC in the menu bar, or press Escape / Command-Q.

LAYOUT
  Default automatic layout uses a near-square grid of the selected outputs.
  --row places them left to right. --layout and config.json set explicit
  pixel crops. Canvas fps comes from the outputs unless --fps or config
  overrides it, including 59.94 and 50.

NOTES
  Each output presents on its own refresh. Shared source frames do not
  electrically genlock the ports.
  The canvas uses an unpublished Apple interface (CGVirtualDisplay) isolated
  in VirtualCanvas.swift. It may break on a macOS update.
