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

The view must then submit nothing for a second at the settled screen, nothing for a second while hidden with an update pending, and nothing while the Mac app is hidden or the iPhone app is in the background. Four blinking digits must submit frames only during the fades of two 1.2 s cycles, at least ten a second and at most 60 a second, or the display rate when lower, plus one frame at each fade's end, without preparing rows or uploading glyphs. Under Reduce Motion, and once the digits stop blinking, the next 1.2 s must submit nothing. A blinking block cursor must then submit at most one frame for each of its eight steps a second over two seconds, and at least the two that hide and show it each second, since a loaded machine can fold a fade step into the next. Either bound allows a step for a late wake. It must do that without preparing rows, uploading glyphs or growing the Metal device's allocations. Unfocused, under Prefer Non-Blinking Cursor and in a steady shape the program chose, the next second must submit nothing. The cursor keeps blinking for the hidden view and the backgrounded app. Synchronized output must submit nothing while held, one frame when it closes, and one frame from its watchdog at least a second after an update that never closes.

## Typing

After drawing, the app opens the sample's terminal on the same view against the mock server's `prompt` test, which echoes input. Once focusing the input stops moving the layout and the screen has taken the settled grid, it types `a` through `t`, one key at a time. On a Mac each key goes to the native text input client. On iPhone an XCUITest runner taps each key on the software keyboard, so the key takes the path a person's tap does, and its time starts when UIKit puts it in the input, which leaves the runner's own delay out. A hardware keyboard hides the software keyboard, so the runner fails when it finds no key to tap. Each key records that time, the start of its WebSocket write, receipt of the echo, the frame's submission and the drawable's presentation. The next key waits until the screen shows the echo and its frame completes. The plan's budget is visible echo within two display intervals of receipt, at p95 under recorded load. Key to visible echo includes the mock server, so the table reports it separately.

## The keyboard's motion

On iPhone the app then hides and raises the keyboard four times, twice with a prompt on the last row and twice in an agent's input box above its footer. Each change resizes the grid, and the mock server answers the first pair's resizes after 150 ms, partway through the keyboard's half-second motion, and the second pair's after a second, once it has stopped. The agent then quits, and the app asks for a hardware keyboard by writing a file beside its report. The script connects the simulator's hardware keyboard through CoreSimulator, as Simulator's Connect Hardware Keyboard does, because simctl has no option for it, and removes the file. A new simulator already counts its hardware keyboard as connected while it shows the software keyboard, and connecting it again changes nothing, so the script disconnects it as the simulator boots. Once only the key row shows, the four hides and raises run again with the key row alone, which moves in about 0.4 s. A 120 Hz timer reads the key row's top and the bottom of the cursor's row from the layers Core Animation presents, which carry both the keyboard's animation and the lift, from the change until the drawing shows the new grid and the key row, the row and the grid have been still for 100 ms. It finds the row in the grid the presented frame drew, on the row the resize moves it to, because on a full-screen program's page the answer changes the drawing and the lift together. A frame that presents with Core Animation's transaction counts once a marker layer it moves in that transaction is presented. A frame that presents on its own can reach the screen before the lift changes, so it's sampled as it's submitted, with the lift still presented. At the first frame the key row has moved, the terminal and the views around it lay out again, as output arriving would make them, and the row must stay on the key row's path. The app also hears each grid the terminal publishes, which it sends the server as a resize. For each of the sixteen motions the report keeps every frame with the grid's rows, when each resize left, when the key row started moving and came to rest, when the new grid showed, the gap between the row and the key row at the start and at the end, how far the row ever went under the key row and how far it left the key row's path. Riding the key row, the row has come the same fraction of its way as the key row at every frame, so a step the key row doesn't take leaves the path, and so does an answer that moves the row. A row off the path by anything the report's two decimal places show, 0.01 pt or more, fails the run. So does a motion that sends no resize, more than one, or one after the key row has started moving. An answer that lands outside the motion it was meant for runs that hide and show again, up to three times in all, because a loaded runner can delay the answer, and the report and the summary list each retry. An answer that still misses fails the run, and a pair with a row off the path never runs again.

## Recorded Mac measurements

Five Release passes of `scripts/benchmark-app.sh mac` used clean revision `5d8c657` on a 10-core Apple M1 Max with macOS 27.2.1 and Swift 6.4.2, at 80 × 24 on a 60 Hz display with a 16.667 ms interval. The Mac was on AC power with low-power mode off, and thermal state stayed nominal. None of the five reported contention, with one-minute load averages from 4.8 to 9.4. Three other passes of the same build reported contention, at loads from 10.9 to 21.6, and are left out.

| Pass | Full redraw CPU p95 (ms) | Full redraw GPU p95 (ms) | One-minute load |
| --- | ---: | ---: | ---: |
| 1 | 0.995 | 0.988 | 8.7 |
| 2 | 1.524 | 1.255 | 6.9 |
| 3 | 1.089 | 1.085 | 4.8 |
| 4 | 1.799 | 0.987 | 9.4 |
| 5 | 1.344 | 0.948 | 7.8 |

Each drawing value below is the median of the five passes' p95s, with their range. With ten frames a pass, each p95 is that pass's slowest frame, so the ranges are wide. Across all 50 frames, a full redraw's median is 0.845 ms of CPU and 0.325 ms of GPU, and cursor, one-row and scroll frames take 0.26 to 0.29 ms of CPU.

| Frame | CPU p95 (ms) | GPU p95 (ms) | Receipt to presentation p95 (ms) | Over two intervals |
| --- | --- | --- | ---: | ---: |
| Cold | 7.773 (7.121 to 13.731) | 1.413 (1.291 to 3.180) | 38.286 | 4 of 5 |
| Cursor | 0.885 (0.353 to 1.412) | 0.410 (0.140 to 1.126) | 31.648 | 0 of 50 |
| One row | 0.905 (0.725 to 1.002) | 0.663 (0.330 to 1.185) | 32.053 | 0 of 50 |
| Scroll | 0.863 (0.363 to 0.990) | 0.526 (0.134 to 0.845) | 32.667 | 1 of 50 |
| Full redraw | 1.344 (0.995 to 1.799) | 0.988 (0.948 to 1.255) | 31.596 | 1 of 50 |

Typing's p95 medians over the same passes are 0.294 ms from key to send, 2.470 ms from key to receipt, 31.356 ms from receipt to presentation and 32.081 ms from key to visible echo. Every pass kept receipt to visible echo within the plan's two display intervals, with no typed frame over them. Every pass presented every frame and submitted nothing while settled, hidden or in the background.

Five more passes of `708634c`, under one-minute loads from 150 to 420, took 0.135 ms of CPU at the median for a cursor frame and 0.156 to 0.158 ms for one-row and scroll frames. That's about half what the quiet passes recorded, with no Mac drawing code changed between the two revisions. It points to a quiet Mac running a short frame on a slower clock or an efficiency core, so light frames measure mostly the clock rather than their own work. Most of what remains is getting the render pass descriptor and making the command encoder, about 80 µs under that load. The cursor's quads travel with its draw call rather than in a buffer allocated each frame, which in a profile of 300 cursor frames took building the cursor from about 27 to 5 µs.

## Finding plain-text links

The view looks for plain `http` and `https` addresses only on lines whose rows changed. Timed over the recordings on the M1 Max at `933e55b`, that costs 5 to 8 µs on a frame whose visible lines haven't changed and about a quarter of CPU preparation on an output frame, under 1% of a 60 Hz refresh.
