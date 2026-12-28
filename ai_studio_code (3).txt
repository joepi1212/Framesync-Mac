FrameSync Output
For MacBook Pro, Mac Studio and Mac Pro. Build on the Mac that will run it.

BUILD (Apple Command Line Tools, macOS 12.3+)
  xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx12.3" -O \
    -import-objc-header VirtualDisplay.h FrameSyncOut.swift -o FrameSyncOut

VERIFY VIRTUAL CANVAS (optional, no external outputs needed)
  ./FrameSyncOut --selftest

RUN
  ./FrameSyncOut              every external display except the main one
  ./FrameSyncOut --list       show display IDs
  ./FrameSyncOut --use 3,4,5  only these displays
  ./FrameSyncOut config.json  your own crops ("source": 0 creates the canvas)

  Connect outputs as extended displays and set their resolutions first.
  Allow Screen Recording for Terminal if asked, then run again.
  Play your program full screen on "FrameSync Canvas".
  Quit from SYNC in the menu bar.

LAYOUT
  Outputs follow their left-to-right order in Displays, in a near-square grid:
  2 side by side, 3 or 4 in two columns, 5 to 9 in three.
  How many outputs you can connect depends on the Mac's chip.

NOTES
  The canvas uses an unpublished Apple interface (CGVirtualDisplay).
  Physical port scanouts are not electrically genlocked across ports.