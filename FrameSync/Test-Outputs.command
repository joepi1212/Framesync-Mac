#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
"./FrameSync.app/Contents/MacOS/FrameSync" --probe
