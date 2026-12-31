# FrameSync Mac

Two experimental macOS tools for multi-display playback. They help you **align content and measure timing**. They cannot lock physical scanout across ports.

| Tool | What it does |
| --- | --- |
| **FrameSync** (`FrameSync/`) | Menu-bar monitor. Estimates per-display refresh offset and drift from macOS display-link predictions, logs CSV, and can match or reapply display modes. |
| **FrameSync Output** (`FrameSyncOut/`) | Creates a hidden canvas, captures it, and presents a crop on each of up to several outputs. |

## What these tools can and cannot do

Software on a Mac **cannot** genlock HDMI, DisplayPort, or SDI scanout. Each port still has its own timing generator.

What you can get:

- The same source frame drawn on every FrameSync Output window.
- Predicted refresh offsets from macOS, **within one frame**. A reading of 0.000 ms can still hide a whole-frame slip.
- Warnings when advertised rates differ (59.94 and 60 are different).

What you cannot get from this software alone:

- Electrical frame lock between cables.
- Proof that an LED wall is seam-perfect.
- A guarantee that macOS restarted a clock after **Reapply group**. If every selected display is already in the requested mode, macOS often ignores the request.

Seam-perfect sync needs a splitter, wall controller, or genlock cards, plus a shared-timebase measurement of each cable.

## Build

Apple Command Line Tools or Xcode are required. Nothing in this repository is a prebuilt notarized app.

```bash
xcode-select --install   # if needed
bash FrameSync/Build.command
bash FrameSyncOut/Build.command
```

`FrameSync/Build.command` runs the portable C tests, builds `FrameSync.app`, and ad-hoc signs it. Set `CODESIGN_IDENTITY` to use another identity.

`FrameSyncOut/Build.command` builds `FrameSync Output.app` with bundle id `local.framesync.output`. Launch that app so Screen Recording permission is granted to FrameSync Output rather than Terminal.

Both scripts skip the Finder reveal when `CI=true`.

## FrameSync monitor

1. Connect show outputs as extended desktops. Keep the operator display separate.
2. Open the built app. On first launch the main / built-in operator screen is **not** selected. Tick **Use** on the show feeds only.
3. Click **Set** on the reference. Offsets are labeled as predicted and wrap at one frame.
4. Export CSV from the panel. The offset column is `predicted_offset_ms_within_one_frame`.

Timing uses `NSScreen.displayLink` on macOS 14 and later, with a `CVDisplayLink` fallback on older systems.

**Match rates** and **Reapply group** save the current modes first. Turn off Show Lock and click **Revert** to restore that snapshot. Changes still use a login-session configuration; quitting does not undo them.

`--probe` samples selected or active independent outputs. Mirrored and timing-less displays are reported and ignored for the exit code:

```bash
FrameSync.app/Contents/MacOS/FrameSync --probe
FrameSync.app/Contents/MacOS/FrameSync --probe 2 3 4 5
```

See `FrameSync/START-HERE.txt` for the field procedure.

## FrameSync Output

```bash
"FrameSync Output.app/Contents/MacOS/FrameSyncOut" --list
open "FrameSync Output.app"
```

Default run uses every external display except the main one, laid out in a near-square grid. Other options:

- `--use 3,4,5` — only these display IDs
- `--row` — left-to-right strip
- `--layout 2:0,0,1920,1080;3:1920,0,1920,1080` — explicit pixel crops
- `--fps 59.94` — canvas rate override
- `config.json` — source, fps, and crops

Crops are pixels. Windows are sized with the display backing scale so a crop that matches the mode fills the output. Each window presents on that display's refresh and records presented frame counts in the SYNC menu.

Quit from SYNC, Escape, or Command-Q. Display reconfiguration rebuilds the windows instead of quitting.

The canvas uses unpublished `CGVirtualDisplay` APIs, isolated in `FrameSyncOut/VirtualCanvas.swift`. That interface may break on a macOS update.

## Tests

Portable C tests (no Mac display APIs):

```bash
cd FrameSync
clang -O2 -std=c11 -Wall -Wextra -Werror Tests/test.c -lm -o /tmp/checks && /tmp/checks
clang -O2 -std=c11 -Wall -Wextra -Werror Tests/transaction.c -o /tmp/transactions && /tmp/transactions
clang -O2 -std=c11 -Wall -Wextra -Werror Tests/trend.c -lm -o /tmp/trends && /tmp/trends
clang -O2 -std=c11 -Wall -Wextra -Werror Tests/safety.c -o /tmp/safety && /tmp/safety
```

GitHub Actions runs those tests on Ubuntu, then builds both tools on `macos-15` and `macos-latest`.
