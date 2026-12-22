# Headless recording measurements

Thrush sustained **1,595.59 MiB/s** at 80 × 24 and resized a grid with 1,000 history rows in **0.255 ms at p95** in the slowest full-history case. The benchmark exercises the emulator directly, from incoming bytes to updated cells and generated replies.

## Recorded Mac measurements

The runner made five consecutive Release runs on a 10-core Apple M1 Max with macOS 27.2.1 and Swift 6.4.2. The Mac was on AC power with low-power mode off. Thermal state stayed nominal. None of the five runs reported contention on the Mac, with one-minute load averages from 4.38 to 4.43. The timings measure elapsed time in the emulator at the listed grid sizes.

Run 3 had the median 80 × 24 ASCII throughput. The workload tables use that complete run. Across the five runs, throughput ranged from 1,580.33 to 1,642.47 MiB/s, a spread of 62.15 MiB/s (3.89% of the median).

| Run | 80 × 24 ASCII (MiB/s) | One-minute load |
| --- | ---: | ---: |
| 1 | 1,630.82 | 4.38 |
| 2 | 1,642.47 | 4.43 |
| 3 | 1,595.59 | 4.43 |
| 4 | 1,580.33 | 4.43 |
| 5 | 1,586.07 | 4.43 |

The sustained-output test feeds 1,048,640 bytes of printable ASCII and line endings in 4 KiB chunks. After one warmup, the runner measures five passes per grid. Each pass verifies the final rows, wrapping, cursor report and 1,000-row history. All three grids cleared the 100 MiB/s target.

| Grid | Receive (MiB/s) | Chunk p50 (µs) | Chunk p95 (µs) |
| --- | ---: | ---: | ---: |
| 80 × 24 | 1,595.59 | 2.208 | 5.083 |
| 40 × 32 | 1,088.90 | 3.375 | 3.667 |
| 80 × 14 | 1,658.59 | 2.125 | 4.875 |

Each of those passes starts a new terminal, which fills its history as the output scrolls. A long build writes over a full history instead, so the runner also feeds the same bytes to a 240 × 60 terminal that keeps its history through every pass. The warmup fills it, and each measured pass writes over a full one. With the 10,000 rows an app can keep, it sustained 7% less than with 1,000 rows, still far above the target.

| History | Grid | Receive (MiB/s) | Chunk p95 (µs) |
| --- | --- | ---: | ---: |
| 1,000 rows | 240 × 60 | 1,911 | 2.458 |
| 10,000 rows | 240 × 60 | 1,779 | 2.500 |

The extra time is the processor's cache, not more work. Each line that scrolls into a full history takes the oldest row and blanks every column of it, 4 bytes a cell, so a pass touches every row in history. 10,000 rows of 240 columns hold 9.2 MiB of cells, within the 12 MiB cache the M1 Max's four performance cores share, and 1,000 rows hold 0.9 MiB. Measured the same way at 60 rows, the cost grows as 10,000 rows near that cache's size, and once they outgrow it at 320 columns, each line misses the cache when it takes the oldest row.

| Columns | Cells in 10,000 rows | 10,000 rows against 1,000 |
| ---: | ---: | ---: |
| 80 | 3.1 MiB | 0% |
| 120 | 4.6 MiB | −1% to −2% |
| 160 | 6.1 MiB | −1% to −7% |
| 200 | 7.6 MiB | −3% to −10% |
| 240 | 9.2 MiB | −2% to −6% |
| 320 | 12.2 MiB | −37% to −38% |

Trimming each row to its text as it enters history would let 10,000 wide rows fit, but it made scrolling three to four times slower, so history keeps whole rows. The pair's rates come from one Release run on the Mac above under a one-minute load of 65. Each width's range spans two Release runs of 40 passes, interleaved with the 8-byte cells they replaced under one-minute loads above 100, which lost 25% to 33% at 200 and 240 columns. Interleaving put each case under the same load, so the ratios hold better than the rates.

A view holds a copy of the terminal it draws while output streams, so the runner also writes over a full history at 80 × 24 while holding a copy taken before each chunk. Each write then starts by copying what it changes that the copy shares, the screen's rows it writes and the page of 256 history slots its lines scroll into, so 10,000 rows cost about what 1,000 do. These are medians of three interleaved Release runs on the Mac above, under one-minute loads near 86, so their ratio holds better than the rates.

| History | Grid | Receive (MiB/s) | Chunk p95 (µs) |
| --- | --- | ---: | ---: |
| 1,000 rows, copy held | 80 × 24 | 497.2 | 10.000 |
| 10,000 rows, copy held | 80 × 24 | 471.3 | 12.380 |

Resizing the normal screen can reflow its history even while Vim’s alternate screen is visible. The table includes every resize that began with **1,000 rows in the normal screen’s history**. Across all 20 recorded resize operations, every p95 fell within the 8.333 ms budget for one 120 Hz frame. The timer measures the synchronous resize call. Each p95 is the median of three Release runs on the Mac above under one-minute loads near 90.

| Active screen | Grid change | Resize p95 (ms) |
| --- | --- | ---: |
| Normal | 80 × 24 → 40 × 32 | 0.194 |
| Normal | 40 × 32 → 80 × 14 | 0.255 |
| Normal | 80 × 14 → 80 × 24 | 0.022 |
| Alternate | 80 × 24 → 40 × 32 | 0.184 |
| Alternate | 40 × 32 → 80 × 14 | 0.158 |
| Normal, at zsh’s prompt | 80 × 24 → 40 × 32 | 0.223 |
| Normal, at zsh’s prompt | 40 × 32 → 80 × 14 | 0.213 |

The last two rows resize at a two-line zsh prompt marked `redraw=1` under 1,100 lines of build output, where the resize keeps the prompt’s rows for zsh to draw again. After each resize the runner plays zsh’s redraw, untimed, and checks that the prompt shows once below the output.

A resize rewraps history and the screen as one list in one walk from the bottom up, so narrowing stops as soon as it has filled history, while widening walks all of it, since joining lines frees rows that older lines then fill. That one walk makes widening 6% to 17% slower than walking each direction its own way, and makes narrowing 21% to 36% faster and preparing a replay twice as fast, so a drag that narrows and widens again comes out ahead. Measured outside the runner, on a build log that fills the 10,000 rows an app can keep, with the median of three runs of 25 resizes under one-minute loads near 165:

| Grid change at 10,000 rows | Resize p50 (ms) | Resize p95 (ms) |
| --- | ---: | ---: |
| 80 × 24 → 40 × 32 | 1.996 | 2.060 |
| 40 × 32 → 80 × 14 | 1.901 | 1.954 |
| 120 × 40 → 200 × 50 | 1.252 | 1.363 |
| 200 × 50 → 240 × 60 | 0.962 | 1.240 |
| 80 × 14 → 80 × 24 | 0.176 | 0.199 |

## Recorded interaction measurements

Each recording first passes an independent reference check for cells, attributes, wraps, cursor, history and modes. The runner then drains 25 passes through the same queue, checking reply bytes and encoded input. All **63 reference checkpoints** passed. Every recording sustained more than twice its largest recorded one-second output volume. [Recording fixtures](../Tests/Fixtures/recordings)

| Recording | Output bytes per pass | Checkpoints | Receive (MiB/s) | Burst drain p95 (µs) |
| --- | ---: | ---: | ---: | ---: |
| Shell workflow (`shell-workflow`) | 426 | 7 | 198.58 | 6.666 |
| Vim detach and resume (`vim-resume`) | 10,578 | 10 | 569.68 | 32.209 |
| Codex session (`codex-session`) | 18,382 | 11 | 269.87 | 155.750 |
| Compiler output (`shell-log`) | 104,167 | 14 | 203.36 | 2,505.208 |
| Swift source in Vim (`vim-swift-dark`) | 7,818 | 7 | 334.47 | 31.542 |
| Swift source in Vim (`vim-swift-light`) | 7,428 | 7 | 327.27 | 29.750 |
| Claude Code emoji (`claude-emoji`) | 22,021 | 7 | 199.61 | 132.166 |

The `claude-emoji` row comes from one Release run on the Mac above with a one-minute load near 82, so its times are rough.

Receive throughput times `Terminal.write` alone over 25 samples and reports the median. Each sample plays the recording on enough fresh terminals to apply at least 8 KiB, so every sample spans tens of microseconds, far longer than the clock’s 42 ns tick. The clock stops while the terminals resize or change palette. Burst drain timing includes queue handling, parsing, input encoding, resizes and reply checks. The queue holds at most 16 events and 8 KiB of output at once. It drains in order and finishes empty on every pass. The report includes each recording’s peak byte rate and queue occupancy.

## Starting a new shell and preparing a replay

The runner also measures two client actions at 80 × 24. The previous shell prints 1,016 numbered lines, leaving 992 in history and 24 on screen. Starting a new shell moves lines 17 through 1,016 into history in order. Its first PTY read is the bracketed-paste enable and `thrush$ ` prompt from the recorded `shell-workflow`. After eight rows from this shell have entered history, preparing for replay retains exactly lines 25 through 1,016 from the previous shell. Each action must leave a blank grid and a visible cursor at row zero, column zero. Applying the recorded prompt must place the cursor in column eight and enable bracketed paste.

The table and generated JSON give p50 and p95 over 25 passes after one warmup. The timers cover only the two synchronous client calls. Preparing input, applying the prompt and checking every retained row happen outside the timers.

## Replaying a screen

A client that attaches, reconnects or falls behind gets a replay, the bytes that redraw the terminal as it stands. The runner replays four kinds of screen with history.

- **links** prints 1,100 lines of `ls --hyperlink` listings and compiler diagnostics at 80 × 24 and 40 × 32, leaving 1,000 rows of history. Every file name and diagnostic links to its file without an id, so the replay writes an id for each one. Each diagnostic's link runs past the 80th column, so it wraps.
- **marked session** runs 300 `swift test` commands at 80 × 24 from a shell whose integration marks where each command's prompt and output start and its exit status, leaving 1,000 rows of history. Each command prints one to eleven lines, and every seventh fails, so the replay sets a mark again before about two rows in seven.
- **shell-log** plays the compiler-output recording to its end and holds it to the reference's last checkpoint. Its final screen keeps 487 rows of history.
- **full history** prints a build in color at 200 × 50, as a wide window keeps it, until it fills the 10,000 rows of history an app can keep at most. Its lines cycle through a bold path with a red `error:`, a line of source, a green ✔ for a passing test and the compiler's progress with wide characters, so the replay is about 1 MB.

Before any timing, a fresh terminal resumes from each replay and must match the live one, history included. The table and generated JSON give the replay's bytes, p50 and p95 over 25 passes, and the fewest instructions one pass retired. These ran on the Mac above with a one-minute load near 22, so the times are rough, and the instructions aren't.

| Screen | Grid | History rows | Replay bytes | p50 (ms) | p95 (ms) | Instructions |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| links | 80 × 24 | 1,000 | 401,227 | 1.065 | 1.316 | 15,338,748 |
| links | 40 × 32 | 1,000 | 209,244 | 0.629 | 0.827 | 9,178,926 |
| marked session | 80 × 24 | 1,000 | 57,774 | 0.289 | 0.369 | 4,812,661 |
| shell-log | 80 × 24 | 487 | 28,545 | 0.528 | 0.645 | 5,375,990 |
| full history | 200 × 50 | 10,000 | 1,026,119 | 5.082 | 5.711 | 85,510,662 |

## Drawing a screen

Every renderer draws the rows ThrushCore builds. [Rendering](../docs/rendering.md#row-buffers) explains them. The runner draws a 200 × 60 screen of source code, listings and links in every style a program sets, with wide characters, emoji and box drawing, at 2× scale. It draws a 200 × 60 screen of a command's output, short lines with a colored count, a wide character and a combining accent that end far from the right edge, as most lines a shell prints do. It also draws a 200 × 60 build log through a viewport, as every view draws, with 150 plain URLs to find, one of them across each line's soft wrap. A touch screen marks the URLs, so it finds them for its frame, while a pointer leaves them unmarked until one is engaged, as on a Mac, so the log draws both ways and counts what the viewport finds after the frame. It draws the log once more with 10,000 rows of history in a canvas a column narrower, before the program answers that grid, so the cold drawing first resizes a copy of the terminal ahead of the answer and must fit one 120 Hz frame of 8.333 ms at p95. A cold drawing builds every row and numbers every glyph, as after a resize or a new font, and for the marked log it first finds the URLs. A warm drawing finds nothing changed, as when the cursor blinks, so it only lists the rows the renderer kept. Each pass must build every row and then none, every row of the styled screen must reach the last column, and the log must find all its URLs. It draws the latest 200 × 60 screen of the [marked session](#replaying-a-screen) in the Mac's 12 pt leading padding, where the command bar fits, and the same text from a shell that marks nothing beside it. The marked screen must draw a failed command's part of the bar and the unmarked one none, so the two rows show what the marks cost a frame. Last, it draws a 200 × 60 conversation as toy shows it, each message beside its sender's avatar in a box of 4 × 2 cells, with a picture in a box of 40 × 12 cells beside the middle rows, and the frame must list all five images with their PNGs.

The table gives p50 and p95 over 25 passes after three warmups, and the fewest instructions a cold frame retired. These ran on the Mac above with a one-minute load near 22, so the times are rough, and the instructions aren't. Resizing the copy adds about 2.1 million instructions to the log's cold frame, since it reflows only the few screens of history the new screen could take.

| Screen | Grid | Quads | Glyphs | Links | Cold p50 (ms) | Cold p95 (ms) | Cold instructions | Warm p50 (µs) | Warm p95 (µs) |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Styled screen | 200 × 60 | 18,240 | 110 | 0 | 0.382 | 0.420 | 6,513,709 | 7.875 | 8.875 |
| Shell output | 200 × 60 | 2,331 | 31 | 0 | 0.130 | 0.170 | 1,773,439 | 8.125 | 10.459 |
| Linked log | 200 × 60 | 23,784 | 49 | 150 | 0.773 | 0.838 | 13,127,046 | 18.750 | 30.333 |
| Linked log for a pointer | 200 × 60 | 9,724 | 49 | 150 | 0.327 | 0.374 | 5,488,056 | 9.167 | 13.042 |
| Resized ahead | 199 × 60 | 23,781 | 49 | 150 | 0.904 | 1.012 | 15,279,693 | 18.708 | 22.500 |
| Marked commands | 200 × 60 | 2,470 | 35 | 0 | 0.087 | 0.109 | 1,556,722 | 8.125 | 10.459 |
| Unmarked commands | 200 × 60 | 2,469 | 35 | 0 | 0.085 | 0.113 | 1,556,543 | 8.125 | 11.250 |
| Avatars and a picture | 200 × 60 | 3,603 | 38 | 0 | 0.267 | 0.278 | 3,723,318 | 8.833 | 9.250 |

Text on the theme's colors [keeps its contrast](../docs/design/README.md#colors-a-program-sets), so a cold frame checks every cell on one of the palette's colors. Measured on 73e84822, the check took Styled screen's cold frame from 6,581,392 instructions to 6,665,919, 1.3% more, and landed as 84801e01. Shell output and Linked log stayed within noise, at 1,847,214 and 13,319,543.

## Dragging a selection

A drag moves the selection's head to what's under the pointer or finger at every move and draws whenever the selection changes. The first two gestures cross the 200 × 60 build log above through every eighth column of every row, 1,501 moves each way, and the table gives p50 and p95 for one move or step with its drawing, over every move of 10 passes after two warmups.

- **Double click** selects the log's first word and drags by word to its last cell, asking the viewport for the word under the pointer at every move. Each pass must select the first word, then the whole log, and a move's drawing must rebuild no more than the row the selection's head left and the one it reached.
- **Long press** holds the first word with history full and drags by cell to the last cell, while the program prints a line as wide as the grid each time the finger reaches another row. Each line drops history's oldest row, so the press moves up with its word. Then the selection's end handle drags back to the first cell. The press must keep its word through all 59 lines, and a move must rebuild no more than the three rows a head crosses when output moves it up before the finger reaches the next row.
- **Past the edge** presses mid-log with history full and holds the drag 30 rows' height above the top, stepping at 120 Hz until the oldest line shows, then 30 rows' height below the bottom until the latest shows again. Each step scrolls the whole rows due, two or three after the first, and draws. The selection must reach the oldest line and then the screen's last row, and a step must rebuild no more than the rows it scrolls in and the row the head left.

These ran on the Mac above with a one-minute load near 29, so the times are rough. Past the edge ran with a load near 500, and Long press, once its lines grew as wide as the grid, with a load near 260, so their times are rougher still.

| Gesture | Grid | Moves | Drawn | Most rows built | Move p50 (µs) | Move p95 (µs) |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Double click | 200 × 60 | 1,501 | 757 | 2 | 36.375 | 41.791 |
| Long press | 200 × 60 | 3,002 | 2,994 | 3 | 21.125 | 32.500 |
| Past the edge | 200 × 60 | 771 | 771 | 4 | 45.125 | 61.167 |

## Finding

[Find](../docs/design/find.md) scans the content each time the query changes, and with find open each frame updates the matches as output arrives. The runner plays the compiler output recording, `shell-log`, line by line into a 200 × 60 terminal until history holds 1,000 rows, and finds "unit", which each compile line holds twice, through a viewport at 2× scale.

- **Typing** finds next after each of the query's four letters and draws the frame. Each pass must find every match a copy of the whole content holds, more than history's rows, and start from the newest. The table gives p50 and p95 for one keystroke over 25 passes after three warmups.
- **Output streams** plays the recording again, 1,709 lines one frame a line, as at the latest, and each frame takes a new copy of the terminal and draws, with find open and then the same frames with find closed. The matches that followed every line must be the ones a new viewport finds. The table gives p50 and p95 for one frame over five passes after one warmup.

Instructions are what a keystroke, or a frame with find open, retired on average over the pass that retired fewest. These ran on the Mac above with a one-minute load near 300, so the times are rough, and the instructions aren't.

| Workload | Grid | Matches | p50 (µs) | p95 (µs) | Instructions | Closed p50 (µs) | Closed p95 (µs) |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Typing | 200 × 60 | 2,114 | 918.500 | 1,003.458 | 12,811,308 | | |
| Output streams | 200 × 60 | 2,114 | 93.709 | 101.708 | 1,192,464 | 47.958 | 50.750 |

## Erasing a command

Text a delete key erases [fades out](../docs/rendering.md#when-a-frame-draws), so a person holding Backspace leaves a short trail of letters fading behind the cursor. The runner plays the compiler output recording, `shell-log`, into a 200 × 60 terminal until history holds 1,000 rows, puts a command line of 149 letters and spaces at the prompt and holds Backspace. Each key repeat, 30 ms apart as at the Mac's fastest, erases one character as bash echoes it, and the view takes the key, shows the new copy of the terminal and draws the frame at 2× scale while the letters before it fade. Every frame must fade something. The same keys with nothing fading, where the echo follows no delete key, must fade nothing, and the table gives them beside the fade. It gives p50 and p95 for one key over 25 passes after three warmups, and the instructions a key retired with the fade, on average over the pass that retired fewest. These ran on the Mac above with a one-minute load near 12, so the times are rough, and the instructions aren't. The fade adds about 1.5 µs to a key.

| Workload | Grid | Keys | Fading p50 (µs) | Fading p95 (µs) | Instructions | Plain p50 (µs) | Plain p95 (µs) |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Holding Backspace | 200 × 60 | 149 | 37.667 | 40.500 | 450,049 | 36.083 | 39.000 |

## Jumping between commands

The viewport jumps between a shell's commands and selects one command's output by the command marks. The runner runs the marked session above at 200 × 60, leaving 1,000 rows of history, and reads it through a viewport at 2× scale. It jumps from the latest command to the oldest and back to the latest, and at each stop on the way back selects the output of the command whose prompt is at the top. Each jump and each selection draws the frame. Each pass must stop at every command above the screen on the way up and on the way down, and select output at each. Then a build prints 9,990 lines under one prompt, and the pointer moves down the Mac's 12 pt leading padding beside the middle of its output, a row each move, where the build's bar shows. Each move draws the frame, and each must find the build, whose prompt is thousands of rows above the view, so a move beside a long command must cost what one beside a short command does. The tables give p50 and p95 for one jump, one selection and one move over 25 passes after three warmups. These ran on a Mac with a one-minute load in the hundreds, so the times are rough.

| Session | Grid | Commands | Jumps | Jump p50 (µs) | Jump p95 (µs) | Selections | Select p50 (µs) | Select p95 (µs) |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Marked session | 200 × 60 | 151 | 284 | 56.500 | 70.417 | 143 | 40.416 | 62.416 |

| Build | Grid | Lines | Moves | Move p50 (µs) | Move p95 (µs) |
| --- | --- | ---: | ---: | ---: | ---: |
| Build log | 200 × 60 | 9,990 | 60 | 13.167 | 14.292 |

## Reading the screen

A screen reader moves through the rows on the canvas as one text, and the viewport lays it out, with where each cell's text lies in it, when VoiceOver asks after a change. The runner reads the 200 × 60 build log above, whose 30 lines each wrap once, so it reads as 30 lines. The text must match a copy of the whole screen, which joins each wrap the same way. The table gives p50 and p95 over 50 passes after three warmups, and the fewest instructions one pass retired. These ran on the Mac above with a one-minute load near 900, so the times are rough, and the instructions aren't.

| Screen | Grid | Lines | UTF-16 units | p50 (µs) | p95 (µs) | Instructions |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Linked log | 200 × 60 | 30 | 10,262 | 313.667 | 2,668.625 | 4,988,693 |

## Receiving a large copy

A program can copy up to 10 MB to the clipboard with OSC 52, and the client hands the view a copy of the terminal after each read while the rest still arrives. The runner writes a 10,000,004-byte OSC 52 copy, 7,499,997 bytes of text as base64, to an 80 × 24 terminal in 4 KiB chunks. After each chunk it takes a reader's copy and holds it in a mailbox until the next replaces it, as the view's `OutputMailbox` does. The text must reach the app whole. A reader's copy that shared the payload still arriving would have each write copy all of it, so a pass would grow with the square of the copy's size. The table gives the receive rate over the writes and copies, p50 and p95 for one chunk over five passes after one warmup, and the fewest instructions one pass retired. Decoding the base64 once the copy ends takes most of each pass. These ran on the Mac above with a one-minute load near 165, so the times are rough, and the instructions aren't.

| Copy | Grid | Receive (MiB/s) | Chunk p50 (µs) | Chunk p95 (µs) | Instructions |
| --- | --- | ---: | ---: | ---: | ---: |
| OSC 52, 10,000,004 bytes | 80 × 24 | 418.92 | 0.625 | 0.833 | 325,227,743 |

## Receiving images

Toy shows a conversation's avatars and pictures with kitty's graphics protocol as it loads, sending each PNG once in base64 chunks of 4,096 characters between lines of text, and the client hands the view a copy of the terminal after each read. The runner sends twelve avatars of 9,000 bytes and four pictures of 240,000 bytes, 1,428,367 bytes with their commands and text, to an 80 × 24 terminal in 4 KiB chunks, and takes a reader's copy after each. Every PNG must arrive whole, and the reader's last copy must be as new as the terminal. A reader's copy that shared an upload still arriving would have the next chunk copy the PNG so far. The table gives the receive rate over the writes and copies, p50 and p95 for one chunk over five passes after one warmup, and the fewest instructions one pass retired. These ran on the Mac above with a one-minute load near 22, so the times are rough, and the instructions aren't.

| Images | Grid | Receive (MiB/s) | Chunk p50 (µs) | Chunk p95 (µs) | Instructions |
| --- | --- | ---: | ---: | ---: | ---: |
| 16 PNGs, 1,428,367 bytes | 80 × 24 | 140.36 | 23.542 | 31.792 | 58,081,519 |

## Hearing bells and notifications

A build or an agent rings the bell and posts notifications as its output streams, and the client reads what each write rang and posted before the next starts them over. The runner writes a 1,389,476-byte build log of 20,000 styled lines to an 80 × 24 terminal in 4 KiB chunks. It rings the bell after every eighth line, 2,500 in all, and posts a notification after every 64th, 312 in all, with OSC 9 and OSC 777 by turns. After each chunk it reads the bells and notifications, as the client does. Every one must reach the app in order. The table gives the receive rate over the writes and reads, p50 and p95 for one chunk over five passes after one warmup, and the fewest instructions one pass retired. These ran on the Mac above with a one-minute load near 720, so the times are rough, and the instructions aren't.

| Log | Grid | Receive (MiB/s) | Chunk p50 (µs) | Chunk p95 (µs) | Instructions |
| --- | --- | ---: | ---: | ---: | ---: |
| Build log, 1,389,476 bytes | 80 × 24 | 703.85 | 5.250 | 8.542 | 32,874,699 |

## Shaping the pointer

Toy splits its screen into panes whose edges a person drags. As the pointer moves, toy redraws the line under it and its status row in one synchronized frame, and as the pointer reaches an edge it shapes the pointer with OSC 22 `ew-resize`, then gives it back with an empty one as it leaves. A view reads the shape after each frame it draws. The runner sweeps the pointer across an 80 × 24 screen and back with an edge at column 40, 12,000 moves and 300 shapes in 3,808,972 bytes, and writes them in 4 KiB chunks. After each chunk the pointer must have the last shape the chunk set. The table gives the receive rate over the writes and reads, p50 and p95 for one chunk over five passes after one warmup, and the fewest instructions one pass retired. These ran on the Mac above with a one-minute load near 58, so the times are rough, and the instructions aren't.

| Moves | Grid | Receive (MiB/s) | Chunk p50 (µs) | Chunk p95 (µs) | Instructions |
| --- | --- | ---: | ---: | ---: | ---: |
| 12,000 moves, 3,808,972 bytes | 80 × 24 | 192.70 | 20.041 | 20.750 | 369,904,283 |

## Listing local addresses

A client lists the pages on the shell's computer that programs print, such as a dev server's `http://localhost:5173/`, by reading the screen a moment after output, at most ten times a second. A read looks only at the rows that changed since the last one. The runner reads the 200 × 60 build log above, whose 30 lines each name one page on `localhost` among five other URLs. Cold, every row is new to the reader, as after a program redraws the screen, and the read must list the eight newest addresses, lowest first. As output streams, each pass prints one more line with a dev server's addresses at the bottom, which scrolls the screen, and the read must list the new one first. The table gives p50 and p95 for one read over 50 cold passes after three warmups and 500 streaming passes after 20, and the fewest instructions one read retired. Finding the URLs in the rows that changed takes most of each read. These ran on the Mac above with a one-minute load near 52, so the times are rough, and the instructions aren't.

| Read | Grid | Listed | p50 (µs) | p95 (µs) | Instructions |
| --- | --- | ---: | ---: | ---: | ---: |
| Cold | 200 × 60 | 8 | 528.125 | 557.959 | 8,787,472 |
| Output streams | 200 × 60 | 8 | 46.209 | 51.167 | 542,948 |

## Run the benchmark

From the package root, run `swift run -c release ThrushBench`. The runner writes `.build/benchmarks/headless.json`, or the path given with `--output`. It fails without writing a report if a recording misses a reference checkpoint, reply or encoded input, drops a byte, sustains less than twice its recorded peak or takes longer than one 120 Hz frame to resize at p95, or if zsh's redrawn prompt doesn't show once after a resize, or if a terminal resumed from a replay differs from the live one or a drawing doesn't build every row once and then none, misses a URL or doesn't list an image with its PNG, or a drag doesn't select what its gesture reaches or rebuilds rows its selection or scroll didn't change, or find misses a match a copy holds or its matches after output differ from a new viewport's, or holding Backspace leaves a frame with nothing fading or fades without a delete key, or a jump between prompts misses a prompt or a stop selects no output, or a move beside the build's output doesn't find the build, or the log's accessible text doesn't read as a copy of it does, or the OSC 52 copy or a kitty image doesn't reach the app whole, or a bell or notification in the build log doesn't reach it in order, or the pointer doesn't take each shape toy sets by the end of the write that sets it.

To record a result, build the Release executable once and collect five consecutive runs.

```sh
swift build -c release --product ThrushBench
bin_dir=$(swift build -c release --show-bin-path)
for run in 1 2 3 4 5; do
  "$bin_dir/ThrushBench" --output ".build/benchmarks/run-$run/headless.json"
done
```

Each report records the load average and sets `environment.contended` when the one-minute load exceeds the active core count. Rerun the series if any run is contended. Sort the five 80 × 24 ASCII receive rates and use the middle run.

## Compare two builds

To tell whether a change to ThrushCore costs time, count what the processor did rather than timing it. `ThrushBench --workload` feeds one [comparison workload](comparison.md#workloads) to a fresh terminal on each pass, and `/usr/bin/time -l` reports the instructions the process retired and the cycles it took. A run with zero passes counts startup, so subtract it.

```sh
python3 Benchmarks/comparison/workloads.py .build/comparison/workloads
/usr/bin/time -l "$bin_dir/ThrushBench" --workload .build/comparison/workloads/vim.bin 80 24 4096 0 30 1000
```

After the file come the columns, rows, chunk size, warmup passes, measured passes and history limit. Build each revision into its own binary and run them in a fresh random order for every sample, so load on a shared Mac falls on all of them alike. Take 7 samples of each at 80 × 24 and 240 × 60, then compare median cycles and minimum instructions. The same binary can retire up to 1% more instructions in one process than in another on ascii, scroll and region, so the minimum is the steadier count.

A change to the replay needs no separate run, because the replay table counts its own instructions around each replay. Run ThrushBench from each build and compare the two reports' `replays`. Their instructions stay within 0.02% from run to run, even on a loaded Mac.

Two kinds of noise decide whether a difference belongs to the change.

- **Run to run.** A binary measured against itself stays within 0.1% on instructions and 1.2% on cycles. ThrushBench's recording and resize medians stay within 2.5%. Resize medians move in steps of the clock's 42 ns tick, which is 2.3% of the 1.8 µs a recorded Vim narrowing takes, so time a smaller difference over many resizes.
- **Code placement.** Any edit to ThrushCore can move where the linker puts the hot loops, which changes cycles and instructions without changing what the code does. To measure it, add a file whose name sorts ahead of the rest of `Sources/ThrushCore` with an unused function, and build with `swift build -c release --product ThrushBench --disable-dead-strip` so the function stays. Each added copy of its middle line moves the code after it by 8 bytes, which `nm` confirms for `Terminal.write` and `Screen.print`. The same function at the end of a folder moves the hot loops against each other, as an edit between them does. Name each copy for its folder, as in `Parser/ZZPadParser.swift`, because a target can't hold two files of one name.

```swift
@inline(never) public func layoutPad(_ x: UInt64) -> UInt64 {
    var x = x
    x = (x ^ (x >> 13)) &* 0x9E37_79B9_7F4A_7C15
    return x
}
```

The layout band is how far placement alone spreads each workload. It comes from 24 builds: an unpadded one, seven that put `Terminal.write` at seven of the eight 8-byte offsets in a 64-byte cache line, and sixteen with 0 to 15 copies at random at the front and at the end of `Functions`, `Parser` and `Screen`. Both kinds of move matter: the slowest vim and codex builds move the hot loops against each other, and the slowest shell and wide builds move only the front. The medians of 24 builds also spread by noise alone, so each cycle band is the gap between one run's slowest and fastest builds measured again in a second run, averaged with the same gap the other way round. Each instruction band is the spread of the builds' minimums over both runs, which noise barely touches. The two runs took 11 and 21 interleaved samples on the Mac above with Swift 6.4.2, at a one-minute load of 13 to 275. Where nine builds that moved only the front, at a load of 10 to 35, spread a workload further, the table keeps their wider number.

A difference inside its workload's band is placement. A difference outside it gets a second run, and if it holds, it belongs to the change. To settle a difference near its band, build both revisions with the same few pads and compare them across all of those builds, because placement scatters each revision around its own center while a change moves the center.

| Workload | Cycles, 80 × 24 | Cycles, 240 × 60 | Instructions, 80 × 24 | Instructions, 240 × 60 |
| --- | ---: | ---: | ---: | ---: |
| ascii | 2.0% | 2.4% | 0.72% | 0.53% |
| scroll | 2.0% | 3.0% | 0.95% | 0.85% |
| cursor | 0.8% | 0.6% | 0.05% | 0.05% |
| sgr | 0.8% | 1.3% | 0.10% | 0.15% |
| wide | 1.8% | 1.4% | 0.14% | 0.07% |
| shell | 2.6% | 1.6% | 0.16% | 0.20% |
| codex | 2.1% | 2.1% | 0.09% | 0.09% |
| vim | 2.2% | 1.7% | 0.20% | 0.18% |
| region | 1.6% | 1.0% | 0.57% | 0.52% |
