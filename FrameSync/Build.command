#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if ! xcrun --find clang >/dev/null 2>&1; then
  echo "Apple Command Line Tools are required. Run xcode-select --install in Terminal, then retry."
  exit 1
fi
out="$(mktemp -d "$PWD/LocalBuild.XXXXXX")"
xcrun clang -O2 -std=c11 -Wall -Wextra -Werror Tests/test.c -o "$out/checks"
"$out/checks"
xcrun clang -O2 -std=c11 -Wall -Wextra -Werror Tests/transaction.c -o "$out/transactions"
"$out/transactions"
xcrun clang -O2 -std=c11 -Wall -Wextra -Werror Tests/trend.c -o "$out/trends"
"$out/trends"
xcrun clang -O2 -std=c11 -Wall -Wextra -Werror Tests/safety.c -o "$out/safety"
"$out/safety"
xcrun clang -O2 -std=c11 -Wall -Wextra -Werror Tests/align.c -o "$out/align"
"$out/align"
app="$out/FrameSync.app"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
xcrun --sdk macosx clang -arch "$(uname -m)" -mmacosx-version-min=12.3 -O2 -fobjc-arc -fblocks \
  -Wall -Wno-deprecated-declarations Source/Main.m -framework Cocoa -framework CoreGraphics \
  -framework CoreVideo -framework QuartzCore -o "$app/Contents/MacOS/FrameSync"
identity="${CODESIGN_IDENTITY:--}"
codesign --force --sign "$identity" "$app"
codesign --verify --strict --verbose "$app"
cp Test-Outputs.command "$out/"
echo "Built $app"
if [ -z "${CI:-}" ] && [ -t 1 ]; then
  open -R "$app"
fi
