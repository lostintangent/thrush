# Measuring Thrush for Mac

`scripts/bench-app.sh` measures Thrush for Mac against [the bars its spec sets](../docs/app/README.md#how-we-know-its-right). It measures the frame bar, that every tab and split motion, divider drag, window resize and the quick terminal's summon and dismiss finishes each frame's main-thread work in under 8.3 ms and the display never shows a frame twice, and the launch, idle and memory bars. Of the response bar, it measures that a key, click or shortcut changes the screen in the next frame, and the library's [Mac echo check](../docs/testing.md#mac) measures that a keystroke's echo draws within the library's budget.

```sh
scripts/bench-app.sh
scripts/bench-app.sh --no-build -- -NSRequiresAquaSystemAppearance YES
scripts/bench-app.sh -- --each 60
```

**The run.** The script builds the app with its benchmark, `ThrushAppBench` in `App/Benchmarks`, which Thrush.app ships none of, and copies it under a bundle ID of its own, with its own server, folder and defaults, so it never touches the workspace or login item of a Thrush someone is using. The copy opens one window and plays every motion in [the design](../docs/app/design.md) at real speed, with a half-second rest after each:
- From five tabs, New Tab, Close, and the tabs growing back once the pointer leaves the strip.
- Select, Type a line into the selected shell a key at a time and clear it, and Reorder by dragging a tab three places and back.
- The palette opening, two letters typed into it, and Esc closing it, then opening again with each letter timed on its own.
- Close several by clicking three times on one spot as each tab's close button slides under it, the tabs growing back, and Reopen three times.
- Pin and Unpin.
- Split, a divider drag, Even, a second Split and a corner drag, moving a split within its column and across columns and back, Maximize and restore, and Close split twice.
- Resize the window 320 pt narrower and back over 1.6 s, inside a live resize as dragging its edge makes one.
- Summon the quick terminal with its hotkey and dismiss it, first cold, which starts its terminal and makes its sheet, then into the sheet already made.

Each round of motions ends where it began, and `--each` with a number of seconds repeats each round for that long, for the spec's scripted minute of each. Arguments after `--` reach the app, such as `-reduceMotion YES`.

**The build.** After the motions, the run opens tabs until there are 20, makes the window 80 columns wide, and has each tab's shell print a build's log of 10,100 colored lines, so each keeps 10,000 rows of history. Once the app is quiet, it reads:
- **Memory:** the physical footprint of the app and of its server, the number Activity Monitor shows as Memory.
- **Idle:** the processor time the app uses over 5 s with nothing changing, and how often its main thread wakes, counted once the main thread has slept through a quarter second. The app rests twice, first as the last tab left it, whose cursor blinks only while the app is active, then with nothing taking typing.
- **Streaming:** the processor time the app spends each second while one tab streams the log at about 1,000 lines a second, shown and then hidden behind another tab.

**The launch.** Then the script opens the app again, which restores the 20 tabs from the server. The app times each step from the moment its process started to the display frame that shows it: its window, its selected shell taking keys, and every tab's shell attached with its history replayed. Beside each wall time it records the processor time its threads used by then, which a busy Mac doesn't stretch.

Runs on one Mac take turns. Every checkout's copy shares the bundle ID's folder, defaults and saved state, and two runs at once would time each other's frames.

**On a hosted Mac.** The [App benchmark workflow](../.github/workflows/app-benchmark.yml) plays the run on a hosted Apple M1 (Virtual), with the Mac a person has as the E2E runner sets it up. That Mac is slower and busier than the reference Mac, so its numbers judge a change against what came before it, never the bars, as [the plan](../docs/plan.md) says of hosted runs. Given a base, it builds the base's app too and alternates the two apps' runs, so each round compares them under the same load, and the job's summary shows each motion's and each launch step's median as base then head. It keeps every report with the run.

```sh
gh workflow run app-benchmark.yml --ref BRANCH -f base=main
```

The app plays the run in process. It presses, drags and clicks the strip with events sent to its window, presses the quick terminal's hotkey with the event the system sends the app for it, and calls what the menus and keys call for the rest, so it needs no permission and never moves the pointer. For the run alone the hotkey is ⌃⌥⇧⌘F20. The run never brings the app forward, but the quick terminal's sheet has the keyboard for the second or so it shows, as it would for anyone who summons it. A motion that doesn't do what it plays fails the run, so the run never measures a motion that didn't happen.

**What it measures.** The window's display link marks each frame, and a run loop observer times each stretch the main thread is awake. For each frame, the app records:
- **Work:** the main thread's processor time. Time other processes take its core doesn't count, so a busy Mac still measures the app.
- **Awake:** the main thread's wall time, which does count them.
- **Other:** the processor time of the app's other threads, such as its clients' readers.
- **Missed:** frames the display showed twice because the main thread was still busy.

A motion meets the bar when its worst frame's work is under 8.3 ms and it misses no frame. The reference Mac's display runs at 60 Hz, so 120 Hz itself is confirmed on a ProMotion display before each release. Each motion is a signpost interval in Instruments' Points of Interest, and the app prints each motion's wall-clock start, so a profile or a screen recording finds its frames. The report lands in `.build/benchmarks/app.json`, with the commit, the machine and the load average before and after.

**What it holds to the design.** On the same display link, the run notes where every tab and every terminal's or page's canvas is in each frame, and where the quick terminal's sheet is on the screen, once the main thread has laid the frame out and committed it, since SwiftUI lays out a change made between frames only in the next one. After the motions it prints what each rule of [the design](../docs/app/design.md) measured at its worst, with the design's words beside one that broke:
- A spring brings everything within half a point of its place in more than half its duration and less than twice it, by the design's numbers. A play with a frame more than 50 ms late isn't timed, since that time is the Mac's.
- A divider's edge overshoots by no more than half a point. A canvas that shows nowhere it showed the frame before, as a moved split's does where it lands, starts again there.
- The grids start right under the strip, and below it the canvases never part by more than a divider's point and never overlap, but for a maximized split over the ones it covers. Each canvas counts only where it shows, inside the views that clip it, such as a new split's grid its divider is still uncovering, and the empty canvas a moved split leaves counts as one.
- Selecting a tab moves no tab, and closing several keeps the capsule's width.
- The press, key or command that starts a motion moves something in the next display frame, counted from the input to the first frame where a tab, the selection or a canvas has moved, or the quick terminal's sheet has moved or shows. A sheet the window server holds at no opacity doesn't show yet.
- With Reduce Motion no frame falls between where a thing began and where it ended.

It reads only where things are, so how they look still takes a recording. The run moves a split the way a drop lands it, past the lift and the slab, so it can't check that a hover moves no canvas. A recording judges that: while a split is held over an edge, nothing changes outside the slab and its chip.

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
| Maximize | 77 | 0 | 3.62 | 5.10 | 5.17 | 16.7 | 1.70 | 2.44 |
| Close split | 76 | 0 | 3.11 | 5.30 | 3.33 | 5.35 | 1.63 | 2.15 |
| Resize window | 98 | 0 | **8.85** | **9.10** | 12.7 | 15.4 | 2.06 | 2.20 |

Eleven of the fifteen motions meet the bar in this run. Four miss it:
- **New Tab and Reopen** spend 13 to 15 ms in the frame that adds the terminal, building its views and laying out the window. Rebuilding the window's key view loop as the terminal joins lays out the window a second time inside the first.
- **Resize window** spends about 9 ms in every frame, most of it SwiftUI laying out the window's tabs and splits at each new width.
- **Unpin** missed a frame whose work was 3.4 ms. Its awake time shows another process held the main thread's core, and the other run at this commit missed none.

The closes spend 5 to 6 ms in AppKit tearing down the closed terminal's views, under the bar but its largest share.

### Response

One run at a300a200 with the response rule and the Type round, on the same Mac with one-minute load averages between 74 and 114. Every motion moved something in the frame after the input that started it. Split, Even, Maximize and Close split ride the app's own springs on the display link, as the strip's motions do, and settled in 0.37 to 0.43 s with no overshoot. Their canvases never parted by more than a divider's point, a closing split's included, and none overlapped but the maximized split. Split's worst frame took 12.5 ms of work, in the frame that builds the new terminal, as New Tab's does.

SwiftUI's `withAnimation` would start them later. A small SwiftUI app on macOS 27.2.1 shows an animated change first moving its view in the 4th display frame, about 50 ms after the change, both an AppKit view it hosts and a SwiftUI shape, while the same change without animation shows in the next frame.

Typing the line spent 0.8 ms of work at p95. It missed 11 frames, whose work stayed under 2 ms while their awake time reached 188 ms, so another process held the core.

### Moving a split

One run at fbc3eee0 with moving a split, on the same Mac with one-minute load averages between 70 and 115, broke none of the design's rules. Moving a split within its column took 8.14 ms of work at worst and across columns 6.29 ms, with no missed frame. Both settled with no overshoot, their canvases never parted by more than a divider's point, and none overlapped, the empty canvas the split left included. A run at a load near 150 took up to 13.2 ms in one frame of the move across columns, so the worst frame still moves with the Mac's load.

### Resizing at 4 and 20 tabs

Two rounds at ecff74af that play only Resize window, six times at 4 tabs and six at 20, with three splits showing in the selected tab, on the same Mac with one-minute load averages between 48 and 375. Beside the live resize a drag makes is the same resize with only the window's frame set, as the run played it before. Times are work in milliseconds per frame.

| Tabs | Resize | Frames | Work median | Work p95 | Over 8.3 ms |
| ---: | --- | ---: | ---: | ---: | ---: |
| 4 | Live | 1,163 | 7.54 | 8.56 | 10% |
| 4 | Frame only | 1,162 | 8.70 | 10.1 | 67% |
| 20 | Live | 1,160 | **9.19** | **10.5** | **95%** |
| 20 | Frame only | 1,156 | 11.0 | 12.3 | 98% |

A live resize saves 1.2 to 1.8 ms a frame. At 4 tabs most frames meet the bar. At 20 each frame takes about 1.7 ms more and almost none do. That share grows with the tabs the window holds but doesn't show, in laying out the window, where rebuilding the key view loop visits two views for every tab, and in setting its frame.

### The quick terminal

Five runs at 569eb274 and d6d64ec4 that end with the quick terminal's round, four of them with timing logs added, on the same Mac with one-minute load averages between 25 and 102. Times are work in milliseconds per frame, the range of each motion's worst frame across the runs.

| Motion | Work max | Missed |
| --- | ---: | ---: |
| First summon | **17.4 to 20.8** | **1 to 2** |
| Summon | 3.7 to 4.4 | 0 |
| Dismiss | 4.7 to 5.5 | 0 |

Each moved the sheet in the frame after the hotkey. Summons settled in 0.40 to 0.41 s. Dismisses settled in 0.36 s, but one took 0.41 s in a run with a sampler attached, past the 0.4 s a 0.2 s spring allows. Summon and dismiss meet the bar. The first summon misses it in the frame that takes the hotkey, which spends 15 to 20 ms making the sheet and ordering it in:
- **Making the sheet** and its terminal's views takes 8 to 11 ms. Starting the terminal takes under half a millisecond.
- **Ordering the sheet in** for the first time takes 6 to 9 ms, where a summon into a sheet already shown takes about 3 ms in all.

**The launch makes the sheet.** Once the launch first leaves the main thread idle, after Core Animation commits its frame, the app starts the sheet's terminal and makes the sheet, unless no hotkey or menu bar item can summon it and no terminal was kept. That takes 8 to 12 ms, and the first summon only orders the sheet in. Four runs at 9dc8e883 with it, at one-minute load averages of 190 to 320, took 10.9, 8.2, 6.1 and 5.6 ms in the first summon's worst frame, missing one frame in the first run, where Summon's took 5.5 to 6.0. Two of the runs also ordered the sheet in once at no opacity as the launch made it, and the first summon's order-in cost the same, so the app doesn't.

**Text rides the glass.** Two runs were recorded at the display's 60 Hz with ScreenCaptureKit, one with the sheet's terminal full of numbered lines. In every frame of a summon and a dismiss, the lines sit where they sit at rest against the sheet's bottom edge, so no frame shows text behind or ahead of the glass, and the sheet's place and opacity change in the same frame. Every frame shows a place the app set.

**The screen shows the slide 2 or 3 frames after the app sets it.** A dismiss shows each step 2 frames later, every time. A summon starts at 2 frames and moves to 3 a few frames in, and the frame where it moves shows the same place twice. Every summon recorded showed a place twice at least once, and the first summon more often, where the main thread was late. Missed frames count only the main thread's, so the run doesn't see these. Why a summon moves to 3 frames isn't known yet.

**The sheet gives its drawables up while it's away,** as a hidden tab does. The window server keeps the last frame of a window that orders out until it orders in again, so the sheet's terminal lets its surfaces go in the frame its slide ends at no opacity, and the sheet orders out in the next. Before, the sheet kept all three, as a covered window keeps its own, 32.7 MB each at 5728 by 1458 pixels on this display, 98 MB in all, beside the shown tab's three of 5.9 MB, and runs with the quick terminal's round measured 257 to 321 MiB in the app, against 211 MiB before it. Letting them go only once the sheet had ordered out left the one with its last frame, and runs measured 240.7 to 258.0 MiB. Now `vmmap` at the build's measure shows none of the sheet's surfaces, and three runs at 4ce0f972 with the sheet's step, at one-minute load averages of 410 to 560, measured 208.5, 219.0 and 218.0 MiB. Summon's worst frame took 5.3, 6.1 and 13.9 ms, where it makes the sheet's surfaces again, and Dismiss's 4.4, 4.5 and 10.5 ms. The 13.9 and 10.5 came in one run, each in a frame it missed. In another, a click on the trackpad during a summon sent the sheet away, as a click in another app does, so that run's last dismiss summoned it instead.

### The build and the launch

One run at 49ff0e19 on the same Mac, alone behind the lock, with one-minute load averages between 730 and 970.

| Bar | Measured | Against |
| --- | ---: | ---: |
| The app's memory with 20 tabs of 10,000 rows | **596 MiB** | 250 MiB |
| The server's memory | 204 MiB | 250 MiB |
| Processor time at rest | 0.27 ms a second | none |
| Main-thread wakes at rest | 6 in 5 s | none |
| A streaming build, shown | 79 ms a second | |
| The same build, hidden | 22 ms a second | less than shown |
| The window draws | **3,793 ms**, work **356 ms** | 300 ms |
| The selected shell takes keys | **4,715 ms**, work **540 ms** | 500 ms |
| Every tab restored | **4,757 ms**, work 569 ms | 1,000 ms |

The server and streaming meet their bars, and the app at rest is close to nothing. An earlier run at the same commit measured 0.16 ms a second and 2 wakes.

**What wakes the app at rest.** Later runs counted as many as 25 wakes in 5 s, nearly all in the first 0.2 s, because the run started counting once the app's processor time fell, while the main thread still woke at every refresh. It now waits for the main thread to sleep through a quarter second. A run with that wait and the pacer's change below, on the same Mac with the app not active, measured 0.07 ms a second and 2 wakes, then 0.22 ms and 6 wakes with nothing taking typing. Two things wake it:
- **A blinking cursor** draws its two switches a second, as the plan allows, while the app is active and the cursor takes typing. Each switch woke the main thread 8 times: the pacer's timer, the tick that draws, the hop when its frame completes, and 4 more because a paused display link still wakes the main thread at the next 4 refreshes. Every other frame ended with the same 4. The pacer now lets its link go once nothing needs ticks, so a switch wakes it 4 times.
- **AppKit and Core Animation** keep one-shot timers of their own. After the run takes typing from the terminal, Core Animation's timer fired three times half a second apart and AppKit's `update_quiet_safe_quit` once, some with a second wake straight after, which accounts for the second rest's wakes.

**Memory missed for two reasons.** `vmmap` on the app at the end of the build showed:
- **325 MB of IOSurface,** about 3.5 surfaces per tab at about 4.6 MB each. Each hidden tab's Metal layer kept the drawables it drew into, including the last frame it showed. A hidden view now gives them up and draws as it shows, as [rendering](../docs/rendering.md#when-a-frame-draws) explains. A run with that change measured the app at **281 MiB**, 315 MiB less. Select's frame now draws the tab it shows, and its work peaked at 7.5 ms, against 6.6 ms before.
- **224 MB of malloc,** about 11 MB per terminal for 10,000 rows of 80 columns. The server keeps the same rows in its 204 MiB. A cell now takes 4 bytes rather than 8, as [the emulator design](../docs/emulator.md) explains, which halves what history keeps.

With both changes, a run at 9b3c6493 measured **199 MiB** in the app and **129 MiB** in the server, so both meet the bar. A row's first style there makes room for eight, which costs about 20 MiB in each beside room for one, for fewer allocations as a program styles its rows. The run's one-minute load averages of 45 to 95 don't change memory.

**Memory grew again with 5b384b08,** which presents a hidden tab's clear pixel in the Core Animation transaction that hides it. It sized the layer back as the pixel's commands completed, before the screen gave back the last frame's surface, so the layer kept that surface at its own size. Runs at 3583cc1e measured 264 to 283 MiB, and `vmmap` showed 12 to 15 full surfaces, one for most hidden tabs. Sizing a hidden layer to a pixel again in the running app let all but the shown tab's go. The layer now sizes back once the pixel has presented. A run with that change measured **211 MiB**, at one-minute load averages near 1,000, and `vmmap` showed 3 full surfaces, the shown tab's, and a pixel for each hidden tab. Each surface is now 5.9 MB rather than 4.6 MB, because the canvas is 548 points tall against about 440 before, which adds about 4 MB for the tab that shows.

**Launch misses even in processor time.** The app used 356 ms of processor time before its window's first frame, so the window misses 300 ms on an idle Mac too. The wall times here mostly measure the wait for a core at this load.
