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

### Align by retry (experimental, off air only)

Apple Silicon built-in ports often share a GPU reference clock, so rates match while vblank phase is random after each link train. **Align by retry** repeatedly forces a timing restart, measures predicted offsets, and stops when every selected output is within tolerance of the reference.

Use it only off air. Each attempt blanks the selected screens.

1. Match rates first. Select the show outputs and the reference.
2. Turn off Show Lock.
3. Choose **Align by retry…** from the FS menu or the panel. Confirm the prompt.
4. Click **Cancel align** at any time. Failure or cancel restores the saved original modes.

Each attempt switches a selected output to an alternate mode and back. Reapplying the mode a display already has is often ignored, and one Core Graphics transaction can keep only the last mode requested for a display.

```bash
FrameSync.app/Contents/MacOS/FrameSync --align --yes
FrameSync.app/Contents/MacOS/FrameSync --align --yes --use 2,3,4,5 --ref 2 --tolerance 1 --attempts 20 --settle 5
```

Defaults: tolerance 1 ms, 20 attempts, 5 s settle. `--yes` is required. Ctrl-C cancels and restores modes.

Every attempt is written to `~/Library/Logs/FrameSync/align-*.csv` with attempt number, per-output predicted offset, and drift. The command prints a final summary.

Limits:

- Offsets are macOS display-link predictions within one frame, not cable or LED measurements.
- A 0.000 ms reading can still hide a whole-frame slip. Verify with a slow-motion camera.
- After a successful align, residual rate mismatch or drift is reported. Drift means the clocks may not be shared, which is common with docks, adapters, and MST.
- Sleep, unplug, or any later link retrain loses the alignment. Run it again off air.
- This still does not genlock the ports. Seam-perfect sync needs a splitter, wall controller, or genlock cards.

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
clang -O2 -std=c11 -Wall -Wextra -Werror Tests/align.c -lm -o /tmp/align && /tmp/align
```

GitHub Actions runs those tests on Ubuntu, then builds both tools on `macos-latest`.
