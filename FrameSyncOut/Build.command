#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Apple Command Line Tools are required. Run xcode-select --install in Terminal, then retry."
  exit 1
fi
arch="$(uname -m)"
out="$(mktemp -d "$PWD/LocalBuild.XXXXXX")"
app="$out/FrameSync Output.app"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
xcrun swiftc -swift-version 5 -target "${arch}-apple-macosx12.3" -O \
  -import-objc-header VirtualDisplay.h \
  VirtualCanvas.swift FrameSyncOut.swift \
  -framework Cocoa -framework ScreenCaptureKit -framework CoreVideo \
  -framework CoreGraphics -framework QuartzCore -framework IOSurface \
  -o "$app/Contents/MacOS/FrameSyncOut"
identity="${CODESIGN_IDENTITY:--}"
codesign --force --sign "$identity" --entitlements FrameSyncOut.entitlements "$app"
codesign --verify --strict --verbose "$app"
echo "Built $app"
if [ -z "${CI:-}" ] && [ -t 1 ]; then
  open -R "$app"
fi
