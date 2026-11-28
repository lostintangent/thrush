# Measuring the packaged app

`scripts/benchmark-app.sh` builds the Release [end-to-end test app](../docs/testing.md#end-to-end-tests), starts the mock server and runs one benchmark in the app's own window. It draws a fixed workload on the bare Metal view, then opens the sample's terminal on the same view and types into it. The app checks what it measured and prints a table of the values. A failed check names its measured value and fails the run. The report is `.build/benchmarks/app.json`, beside `app.log`.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
scripts/benchmark-app.sh mac
scripts/benchmark-app.sh simulator
```

Run the Mac benchmark from a logged-in, unlocked graphical session, since a locked display returns no presentation timestamps. The simulator run creates a disposable iPhone Duo, briefly opens Settings to send the app through a real background transition, and deletes the phone when it finishes. Pass a directory after the platform to write somewhere other than `.build/benchmarks`. `scripts/test-e2e.sh mac benchmark` and `iphone benchmark` run it through the E2E tests, and the E2E workflow runs both on hosted runners before a release.

The report records the commit and worktree state from packaging, the device model, OS, toolchain, load average, core count, thermal and power state, the grid and the display interval measured in the same window. Frames without a presentation time are counted and left out of the percentiles. A simulator measures a shared Mac's graphics stack, and its SDK reports no presentation time, so iPhone latency needs a physical device. A hosted Mac runner's virtual display reports none either, so hosted runs check the drawing and typing rules, and presentation latency comes from a Mac with its own display. One run shows headroom rather than a timing baseline. Use five quiet passes to estimate variance before setting a timing gate.

## Drawing

The first update draws every row with indexed cyan, default text, single-column digits, a CJK ideograph and a color emoji. Its prefix `A翼🐦Z` must take six cells. Ten rounds follow. Each moves the cursor, replaces text on one row, scrolls a line into the bottom of the viewport and repaints the full grid, all with the same glyphs and styles. The report keeps the SHA-256 of these bytes.

Each frame records CPU preparation, command-buffer GPU time, the host time just before its bytes reach the terminal, its submission and the drawable's presentation. The next update waits for the frame's GPU command to complete. Every frame must complete its command and show a newer generation than the one before. The cold frame must compile the shader before its first content, upload glyphs and prepare every row. Warm frames upload nothing, cursor and one-row frames prepare at most one row, and full redraws prepare every row. The table counts the presented frames that took longer than two display intervals from receipt.

The view must then submit nothing for a second at the settled screen, nothing for a second while hidden with an update pending, and nothing while the Mac app is hidden or the iPhone app is in the background. Four blinking digits must submit frames only during the fades of two 1.2 s cycles, at least ten a second and at most 60 a second, or the display rate when lower, plus one frame at each fade's end, without preparing rows or uploading glyphs. Under Reduce Motion, and once the digits stop blinking, the next 1.2 s must submit nothing. Synchronized output must submit nothing while held, one frame when it closes, and one frame from its watchdog at least a second after an update that never closes.

## Typing

After drawing, the app opens the sample's terminal on the same view against the mock server's `prompt` test, which echoes input. Once focusing the input stops moving the layout and the screen has taken the settled grid, it types `a` through `t` through the native text responder, one key at a time. Each key records the responder action, the start of its WebSocket write, receipt of the echo, the frame's submission and the drawable's presentation. The next key waits until the screen shows the echo and its frame completes. The plan's budget is visible echo within two display intervals of receipt, at p95 under recorded load. Key to visible echo includes the mock server, so the table reports it separately.

## Finding plain-text links

The view looks for plain `http` and `https` addresses only on lines whose rows changed. Timed over the recordings on the M1 Max at `933e55b`, that costs 5 to 8 µs on a frame whose visible lines haven't changed and about a quarter of CPU preparation on an output frame, under 1% of a 60 Hz refresh.
