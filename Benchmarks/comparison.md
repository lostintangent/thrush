# Comparison with other emulator cores

ThrushCore has to outrun the fastest emulator cores we can measure, doing the same work on the same machine. This benchmark feeds identical bytes to ThrushCore, libghostty-vt and @xterm/headless, checks that they finish with the same screen, and reports throughput and allocations. A separate [profile](#profile) shows where ThrushCore spends its time.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
python3 Benchmarks/comparison/run.py
```

The runner needs Node and Bun. It installs the [pinned reference](../Tests/Fixtures/reference/README.md), which supplies @xterm/headless. The first run downloads Zig and the libghostty-vt source release, checks both against pinned SHA-256 digests and builds the library into `.build/comparison/tools`. After that, a full run takes about a minute on the reference machine. Pass `--workloads ascii,vim --rounds 1` for a quick check.

## Where Thrush stands

- **Thrush led libghostty-vt in 15 of 18 conditions.** It led at both grids on the shell recording by 1.09–1.90×, Vim by 1.38–1.90×, Codex by 1.10–1.28×, dense ASCII by 1.16–1.34×, SGR by 1.41–1.51×, cursor addressing by 1.26–1.97× and scrolling by 1.09–1.49×. At 240 × 60 it also led on wide text by 1.07×.
- **Thrush trails on the scroll region.** It ran at 0.72× of libghostty-vt at 80 × 24 and 0.92× at 240 × 60. On wide text at 80 × 24 the two were even at 1.01×. [Where Thrush loses time](#where-thrush-loses-time)
- **Thrush ran faster than both @xterm/headless runtimes in every condition**, by 2.97–19.61×.
- **Screen checks.** Thrush and xterm under Bun matched the Node reference in all 18 conditions, and libghostty-vt in 16. [Screens](#screens)
- **Allocations.** Thrush recorded 21 to 7,786 allocations per workload and libghostty-vt recorded 0 to 1,154. [Allocations](#allocations)

## Identical work

Every core receives the same bytes at the same grid size with a 1,000-row history limit. Each workload runs at 80 × 24 and 240 × 60 and arrives in 4 KiB chunks. No core has an app attached, so replies to queries go nowhere. Each measured pass creates a fresh terminal outside the timed region, then feeds the whole workload.

- **libghostty-vt builds the full screen.** `ghostty_terminal_vt_write` drives cells, styles, cursor, modes, both screens and history.
- **History depth doesn't change its work.** libghostty-vt drops history a whole page at a time, so with the same 1,000-row limit it kept 578 to 964 rows where the others kept 1,000. Every line still scrolls into history, and a dropped page is reused for new rows, so its whole scroll pass allocated 2 times. A separate check on the scroll workload at 80 × 24 raised its limit to 2,000 rows. It kept 1,864 rows, more than Thrush, and ran at 384 to 403 MiB/s against 388 to 407 with the 1,000-row limit. Only an unlimited history, which keeps all 64,616 lines in new pages, slowed it, to 198 to 205 MiB/s.
- **libghostty-vt did less scrolling in two conditions.** Its shell and Vim runs at 240 × 60 retained the alternate screen’s scroll region. Thrush reached 1.90× of its throughput there. [Screens](#screens)

## Method

### Cores

- **ThrushCore** at the recorded revision, built with `swift build -c release`. `ThrushBench --workload` feeds it a `Span` of each chunk.
- **libghostty-vt 1.0.2**, built from its source release with Zig 0.17.1 and `-Doptimize=ReleaseFast`, then linked statically into `Benchmarks/comparison/ghostty.c`. The runner feeds bytes with `ghostty_terminal_vt_write` and reads the final screen through `ghostty_terminal_grid_ref`. It lifts the default scrollback byte cap so history is limited by rows alone, like the other cores.
- **@xterm/headless 6.0.0** with @xterm/addon-unicode11 0.9.0 and Unicode 11 widths active, the [pinned reference](../Tests/Fixtures/reference/README.md). `Benchmarks/comparison/xterm.mjs` runs it under Node 22.18.0 and Bun 1.4.6, and each condition counts the faster runtime. It feeds bytes through `writeSync` on the terminal's core. The public `write` queues the same bytes and parses them in 12 ms slices between timers, so the synchronous call measures parsing and screen updates in the calling process.

### Timing

Each of 5 rounds runs every core once per workload and grid, in a freshly shuffled order, so load on a shared machine falls on all of them alike. Each run is a new process with 3 warmup passes and 3 measured passes. Rates come from the median wall time of the 15 measured passes. The ratio columns divide Thrush's throughput by the other core's, so a ratio below 1 means Thrush was slower. Each ratio pairs the cores within a round, which shared that round's load, and reports the median of those paired ratios with their range in parentheses. The JSON also records each round's median wall time.

### Screen checks

At the end of each run every core reports its visible rows, cursor, active screen and history depth. The runner compares them with xterm under Node, after trimming trailing spaces and clamping a cursor that is waiting to wrap to the last column. libghostty-vt's history depth is recorded but not compared, as [Identical work](#identical-work) explains. The conformance suite checks cell attributes.

### Allocations

A separate pass for ThrushCore and libghostty-vt runs with `Benchmarks/comparison/allocations.c` inserted. It interposes the malloc family, including the typed and zone variants, and anonymous `mmap`, and counts only the outermost call on each thread. Each count covers one measured pass after one warmup. The JavaScript garbage collector manages xterm's memory, so it isn't counted.

### Profile

`Benchmarks/comparison/profile.py` builds ThrushBench, samples ThrushCore with `sample` for 3 seconds on each workload at 80 × 24, and ranks functions by self time. The [Benchmark profile workflow](../.github/workflows/benchmark-profile.yml) runs it on a hosted Mac and uploads the report. That runner is a 3-core Apple M1 (Virtual), so the profile's shares of time carry over to the reference machine but its rates don't. Inlined code counts toward the function it was inlined into, which is why `Terminal.write` carries much of the per-byte work.

## Workloads

Each workload is about 1 MiB, generated deterministically by `Benchmarks/comparison/workloads.py`. The recorded workloads repeat the program output of committed fixtures in `Tests/Fixtures/recordings`, without their resizes, until they reach 1 MiB.

| Workload | What it holds | Bytes | SHA-256 prefix |
| --- | --- | ---: | --- |
| shell | `shell-log`: prompts, a long build log with accented and CJK paths, and a short Vim edit | 1,145,837 | `767d3f9e1f704d06` |
| vim | `vim-edit`, `vim-resume`, `vim-swift-dark` and `vim-swift-light`: full-screen editing and highlighted Swift | 1,058,018 | `097456d6a3acd91c` |
| codex | `codex-session`: a Codex session's styled, cursor-addressed output | 1,066,156 | `ee53772a6d921fcf` |
| ascii | Words in lines of 8 to 200 characters ending in CRLF, so long lines wrap | 1,048,634 | `27549df120fad47a` |
| sgr | 80-cell lines with an SGR before every cell, mixing basic, 256-color and RGB colors with attributes | 1,049,367 | `15e74931214ff067` |
| wide | Lines of CJK ideographs, emoji and words, wrapping wide glyphs at the margin | 1,048,616 | `3e10e33e7379faf1` |
| cursor | Frames that clear the screen, then write 120 words at random positions with occasional EL and ED | 1,049,493 | `41ac6cba6f3aa9bf` |
| scroll | Short numbered lines, so nearly every byte run ends in a scroll into history | 1,048,587 | `3fc3d209db465438` |
| region | 64 lines scrolled inside rows 2 to 20, then a reverse-video status line on row 24 | 1,049,715 | `80c5a714c8ae5cc8` |

## Results

Recorded December 2, 2026 at 07:49 UTC on an Apple M1 Max with 10 cores, macOS 27.2.1 and Apple Swift version 6.4.2. The one-minute load average was 17 at the start and 27 at the end. Within each round the cores ran back to back. The ranges show how their relative rates varied. Two more runs of the same source within 10 minutes of this one moved each ratio to libghostty-vt by at most 0.06. The scroll region at 240 × 60 ran at 0.98× and 0.96× in those runs. [Measured source d4529d2](https://github.com/lostintangent/thrush/commit/d4529d2df9ee98830968098249d5ce5dc6c8ac88)

| Workload | Grid | Thrush MiB/s | libghostty-vt MiB/s | xterm MiB/s | Thrush ÷ libghostty-vt | Thrush ÷ xterm |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| shell | 80 × 24 | 337 | 300 | 56 (Node) | 1.09× (1.07–1.46) | 5.99× (5.90–6.06) |
| shell | 240 × 60 | 332 | 173 | 51 (Node) | 1.90× (1.83–1.95) | 6.50× (6.24–6.53) |
| vim | 80 × 24 | 487 | 351 | 59 (Bun) | 1.38× (1.36–1.40) | 8.01× (7.70–8.73) |
| vim | 240 × 60 | 432 | 235 | 35 (Bun) | 1.90× (1.83–1.90) | 12.32× (11.74–12.94) |
| codex | 80 × 24 | 295 | 270 | 63 (Bun) | 1.10× (1.08–1.15) | 4.60× (4.48–4.83) |
| codex | 240 × 60 | 296 | 227 | 50 (Bun) | 1.28× (1.28–1.37) | 5.10× (4.77–6.08) |
| ascii | 80 × 24 | 1243 | 1062 | 85 (Node) | 1.16× (1.12–1.19) | 14.43× (13.58–15.15) |
| ascii | 240 × 60 | 1502 | 1143 | 117 (Bun) | 1.34× (1.26–1.38) | 12.72× (12.45–13.01) |
| sgr | 80 × 24 | 216 | 154 | 72 (Node) | 1.41× (1.36–1.42) | 2.99× (2.95–3.05) |
| sgr | 240 × 60 | 210 | 141 | 71 (Node) | 1.51× (1.49–1.52) | 2.97× (2.87–3.00) |
| wide | 80 × 24 | 353 | 351 | 81 (Node) | 1.01× (0.99–1.04) | 4.36× (4.28–4.46) |
| wide | 240 × 60 | 372 | 344 | 89 (Bun) | 1.07× (1.06–1.11) | 4.24× (4.11–4.52) |
| cursor | 80 × 24 | 217 | 175 | 46 (Bun) | 1.26× (1.20–1.33) | 4.64× (4.50–4.85) |
| cursor | 240 × 60 | 208 | 105 | 11 (Bun) | 1.97× (1.95–2.02) | 19.61× (18.98–19.70) |
| scroll | 80 × 24 | 458 | 417 | 61 (Bun) | 1.09× (1.08–1.16) | 7.49× (7.21–7.55) |
| scroll | 240 × 60 | 456 | 304 | 53 (Bun) | 1.49× (1.47–1.80) | 8.53× (8.46–8.91) |
| region | 80 × 24 | 339 | 467 | 43 (Bun) | 0.72× (0.63–0.74) | 7.84× (7.00–7.85) |
| region | 240 × 60 | 322 | 348 | 31 (Bun) | 0.92× (0.88–0.96) | 10.31× (9.73–10.82) |

## Screens

libghostty-vt's screens differed on shell and Vim at 240 × 60. Both recordings were captured at 80 × 24, and Vim sets the scroll region to rows 1 to 24 (`ESC[1;24r`) on the alternate screen. When Vim leaves the alternate screen (`ESC[?1049l`), xterm and Thrush return to the normal screen's own region, so the normal screen still scrolls across all 60 rows. libghostty-vt keeps one region for both screens, so a line feed on the bottom row, below that region, doesn't scroll.

The smallest stream that shows it runs at 80 × 10:

```
ESC[?1049h ESC[1;5r ESC[?1049l ESC[10;1H a LF b
```

xterm and Thrush finish with `a` on row 9 and ` b` on row 10. libghostty-vt finishes with `ab` on row 10. At 80 × 24 the region already covers the whole screen, so all three cores agree. The affected runs do slightly less scrolling in libghostty-vt than in the other cores.

## Where Thrush spends its time

Shares of all samples in the [hosted profile](https://github.com/lostintangent/thrush/actions/runs/46833681219), taken at `d4529d2` with 1,526 to 4,563 samples per workload. Each of the 20 functions with the most self time in a workload belongs to at most one category. Unclassified functions and the rest of the samples account for the remainder.

| Workload | Scrolling | Allocation and ownership | Cell writes | Parsing and dispatch | Write loop, decode and scan | Top functions |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| shell | 4% | 12% | 32% | 7% | 21% | `Screen.print` 14%, `Row.writeASCII` 10%, `write` 10% |
| vim | 1% | 10% | 24% | 21% | 21% | `write` 16%, `Row.writeASCII` 12%, `Style.applySGR` 8% |
| codex | 0% | 4% | 11% | 49% | 20% | `write` 17%, `Parser.readSequence` 15%, `Style.applySGR` 12% |
| ascii | 13% | 12% | 43% | 0% | 24% | `Row.writeASCII` 31%, `TextScanner.endOfASCII` 16%, `Buffer.scroll` 13% |
| sgr | 1% | 5% | 19% | 49% | 17% | `Style.applySGR` 32%, `Parser.endOfParameters` 17%, `write` 13% |
| wide | 3% | 3% | 27% | 0% | 64% | `TextScanner.decodeText<let A>` 56%, `Screen.print` 24%, `write` 6% |
| cursor | 0% | 3% | 49% | 27% | 19% | `Row.writeASCII` 20%, `write` 15%, `Row.set` 15% |
| scroll | 17% | 8% | 43% | 0% | 27% | `Row.writeASCII` 33%, `write` 21%, `Buffer.scroll` 17% |
| region | 50% | 3% | 25% | 2% | 17% | `_platform_memmove` 27%, `Row.writeASCII` 18%, `write` 12% |

- **Scrolling** advances lines, appends history, clears recycled rows and rotates scroll regions. On the scroll region most of it is the memory move that rotating row values compiles to.
- **Allocation and ownership** is malloc, free, retain, release, uniqueness checks and hashing.
- **Cell writes** are the screen's print and erase operations, the row writers they call and their blank fills.
- **Parsing and dispatch** covers the `Parser` outside `write`, `Parameters`, `Terminal.perform` and SGR.
- **Write loop, decode and scan** covers `Terminal.write`, the ASCII scanner, UTF-8 decoding and width lookup, with whatever is inlined into them. `Parser.next`, the whole-sequence reader and `perform`'s family switch inline into `write`, so their time counts here.

## Allocations

Allocation counts for one pass. The terminal starts each pass with empty screens and history.

| Workload | Thrush 80 × 24 | Thrush 240 × 60 | libghostty-vt 80 × 24 | libghostty-vt 240 × 60 |
| --- | ---: | ---: | ---: | ---: |
| shell | 3,673 | 3,935 | 134 | 140 |
| vim | 5,915 | 7,786 | 1,154 | 1,154 |
| codex | 3,318 | 3,318 | 475 | 477 |
| ascii | 1,035 | 1,071 | 2 | 9 |
| sgr | 3,083 | 3,191 | 6 | 15 |
| wide | 1,035 | 1,071 | 2 | 9 |
| cursor | 24 | 24 | 0 | 0 |
| scroll | 1,035 | 1,071 | 2 | 9 |
| region | 21 | 21 | 0 | 0 |

A row allocates its cells once, on its first write. A line feed, an erase or a region scroll clears a row in place, so once the screen and 1,000 rows of history fill, steady output stops allocating. Dense ASCII, wide text and scrolling settle at 1,035 allocations at 80 × 24, one for each row the screen and history hold plus a few for the terminal itself. Cursor addressing and the scroll region stay on the screen and allocate 24 and 21 times. A row's style list allocates when the row's first non-default style arrives and again when it grows to the row's width, so per-cell SGR adds 2,048 allocations while its 1 MiB fills the first 1,024 rows. Vim and Codex add style lists the same way. A row's cluster table allocates on the row's first combining mark and stays when the row clears. The shell recording puts an accent on 18,634 lines and allocates 3,673 times. [Where Thrush loses time](#where-thrush-loses-time)

## Where Thrush loses time

At 80 × 24 Thrush trails libghostty-vt on the scroll region and is even with it on wide text. The profile and the code trace each gap to one cost. The [performance plan](../docs/plan.md#keeping-the-core-fast-and-simple) says which of them are worth closing.

| Workload | Thrush ÷ libghostty-vt | Where Thrush loses time |
| --- | ---: | --- |
| wide | 1.01× | Decoding wide text |
| region | 0.72× | Rotating row values |

- **Decoding wide text.** Thrush decodes a run before printing it, as libghostty-vt does, and retires about 10% more instructions per pass on wide text. `TextScanner.decodeText` takes 56% of samples and the screen's print of a run 24%. The two cores are even here, within the spread between rounds, and Thrush leads on wide text at 240 × 60.
- **Rotating row values.** Scrolling a region rotates the 64-byte `Row` values between its margins, and the memory move, `Array.rotate` and `Buffer.rotate` take 40% of samples on the scroll region. Thrush retires about 45% more instructions per pass there. libghostty-vt moves 8-byte row offsets instead.
