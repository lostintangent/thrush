# Measuring Thrush for Mac

`scripts/bench-app.sh` measures Thrush for Mac against [the bars its spec sets](../docs/app/README.md#how-we-know-its-right). Today it measures the frame bar: every tab and split motion, divider drag and window resize finishes each frame's main-thread work in under 8.3 ms, and the display never shows a frame twice. The launch, response, idle and memory bars aren't measured yet.

```sh
scripts/bench-app.sh
scripts/bench-app.sh --no-build -- -NSRequiresAquaSystemAppearance YES
scripts/bench-app.sh -- --each 60
```

**The run.** The script builds the app and copies it under a bundle ID of its own, with its own server, folder and defaults, so it never touches the workspace or login item of a Thrush someone is using. The copy opens one window and plays every motion in [the design](../docs/app/design.md) at real speed, with a half-second rest after each:
- From five tabs, New Tab, Close, and the tabs growing back once the pointer leaves the strip.
- Select, and Reorder by dragging a tab three places and back.
- Close several by clicking three times on one spot as each tab's close button slides under it, the tabs growing back, and Reopen three times.
- Pin and Unpin.
- Split, a divider drag, Even, a second Split, Zoom in and out, and Close split twice.
- Resize the window 320 pt narrower and back over 1.6 s.

Each round of motions ends where it began, and `--each` with a number of seconds repeats each round for that long, for the spec's scripted minute of each. Arguments after `--` reach the app, such as `-reduceMotion YES`.

The app plays the run in process. It presses, drags and clicks the strip with events sent to its window, and calls what the menus and keys call for the rest, so it needs no permission, never moves the pointer and never takes focus. A motion that doesn't do what it plays fails the run, so the run never measures a motion that didn't happen.

**What it measures.** The window's display link marks each frame, and a run loop observer times each stretch the main thread is awake. For each frame, the app records:
- **Work:** the main thread's processor time. Time other processes take its core doesn't count, so a busy Mac still measures the app.
- **Awake:** the main thread's wall time, which does count them.
- **Other:** the processor time of the app's other threads, such as its sessions' readers.
- **Missed:** frames the display showed twice because the main thread was still busy.

A motion meets the bar when its worst frame's work is under 8.3 ms and it misses no frame. The reference Mac's display runs at 60 Hz, so 120 Hz itself is confirmed on a ProMotion display before each release. Each motion is a signpost interval in Instruments' Points of Interest, and the app prints each motion's wall-clock start, so a profile or a screen recording finds its frames. The report lands in `.build/benchmarks/app.json`, with the commit, the machine and the load average before and after.

## Recorded measurements

One run at d84dccec on a 10-core Apple M1 Max with macOS 27.2.1 and a 60 Hz display. The Mac was shared with heavy work, with one-minute load averages between 55 and 185, so awake times are noisy and a motion's worst frame moves by about a millisecond from run to run. Times are in milliseconds per frame.

| Motion | Frames | Missed | Work p95 | Work max | Awake p95 | Awake max | Other p95 | Other max |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| New Tab | 189 | 3 | 3.14 | **15.0** | 5.12 | 18.3 | 0.80 | 5.94 |
| Close | 38 | 0 | 5.38 | 5.61 | 5.47 | 6.15 | 0.97 | 2.69 |
| Tabs grow back | 103 | 0 | 1.60 | 1.69 | 1.60 | 1.70 | 0.12 | 0.21 |
| Select | 76 | 0 | 3.56 | 4.12 | 3.56 | 5.61 | 0.74 | 1.17 |
| Reorder | 147 | 0 | 2.02 | 3.91 | 2.02 | 4.02 | 0.11 | 0.33 |
| Close several | 73 | 0 | 4.77 | 6.06 | 5.63 | 8.15 | 0.85 | 1.94 |
| Reopen | 115 | 0 | 2.25 | **13.2** | 6.06 | 13.9 | 0.18 | 5.41 |
| Pin | 40 | 0 | 1.30 | 2.16 | 1.43 | 3.97 | 0.11 | 0.21 |
| Unpin | 38 | **1** | 1.39 | 3.40 | 5.70 | 6.80 | 0.15 | 0.40 |
| Split | 77 | 0 | 4.37 | 8.28 | 4.74 | 14.3 | 2.14 | 5.30 |
| Drag divider | 74 | 0 | 3.76 | 4.36 | 3.83 | 4.67 | 2.00 | 2.72 |
| Even | 39 | 0 | 3.14 | 3.70 | 3.89 | 3.99 | 1.88 | 2.71 |
| Zoom | 77 | 0 | 3.62 | 5.10 | 5.17 | 16.7 | 1.70 | 2.44 |
| Close split | 76 | 0 | 3.11 | 5.30 | 3.33 | 5.35 | 1.63 | 2.15 |
| Resize window | 98 | 0 | **8.85** | **9.10** | 12.7 | 15.4 | 2.06 | 2.20 |

Eleven of the fifteen motions meet the bar in this run. Four miss it:
- **New Tab and Reopen** spend 13 to 15 ms in the frame that adds the terminal, building its views and laying out the window. Rebuilding the window's key view loop as the terminal joins lays out the window a second time inside the first.
- **Resize window** spends about 9 ms in every frame, most of it SwiftUI laying out the window's tabs and splits at each new width.
- **Unpin** missed a frame whose work was 3.4 ms. Its awake time shows another process held the main thread's core, and the other run at this commit missed none.

The closes spend 5 to 6 ms in AppKit tearing down the closed terminal's views, under the bar but its largest share.
