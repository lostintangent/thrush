# Comparison with other emulator cores

ThrushCore has to outrun the fastest emulator cores we can measure, doing the same work on the same machine: @xterm/headless on every workload, natively and as WebAssembly, and libghostty-vt on everyday ones, while staying smaller than both. This benchmark feeds identical bytes to ThrushCore, libghostty-vt and @xterm/headless, checks that they finish with the same screen, and reports throughput and allocations. ThrushCore built for WebAssembly runs the same workloads beside xterm in V8 and JavaScriptCore, the engines in Node and Bun. A separate [profile](#where-thrush-spends-its-time) shows where ThrushCore spends its time, [Size](#size) weighs what a page loads for Thrush's browser view against xterm.js with its addons, and [Lines](#lines) counts the code in each project, layer by layer.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
bun Wasm/build.ts
python3 Benchmarks/comparison/run.py --wasm Wasm/out/package
```

The runner needs Node and Bun, and uses the first Node on the PATH. It installs the [pinned reference](../Tests/Fixtures/reference/README.md), which supplies @xterm/headless. The first run downloads Zig and the libghostty-vt source release, checks both against pinned SHA-256 digests and builds the library into `.build/comparison/tools`. After that, a full run takes about 4 minutes on the reference machine. Pass `--workloads ascii,vim --rounds 1` for a quick check.

`--wasm` takes the unpacked `thrush` package that [Wasm/build.ts](../Wasm/build.ts) writes, which needs the swift.org toolchain the script names. Build it from the source you measure. Without `--wasm`, the runner times the native cores and xterm alone.

## Where Thrush stands

- **Thrush led libghostty-vt in 16 of 18 conditions.** It led at both grids on the shell recording by 1.11–1.89×, Vim by 1.41–1.90×, Codex by 1.13–1.30×, dense ASCII by 1.16–1.26×, SGR by 1.39–1.48×, cursor addressing by 1.27–1.97× and scrolling by 1.13–1.48×. On wide text it led by 1.02× at 80 × 24 and 1.08× at 240 × 60.
- **Thrush trails on the scroll region.** It ran at 0.74× of libghostty-vt at 80 × 24 and 0.96× at 240 × 60. [Where Thrush loses time](#where-thrush-loses-time)
- **Thrush ran faster than both @xterm/headless runtimes in every condition**, by 2.82–19.77×.
- **Built for WebAssembly, ThrushCore ran faster than xterm in the same runtime in every condition**, by 2.15–22.07× under Node and 2.83–16.52× under Bun. That's 65–82% of native ThrushCore's speed under Node and 68–89% under Bun. [WebAssembly](#webassembly)
- **Size.** Gzipped, a page that shows a terminal loads 5.7% more for Thrush than for xterm.js with its style sheet and the fit, Unicode 11, WebGL, search and web links addons Thrush replaces, 176,022 bytes against 166,507. `thrush/core`'s module, which a server runs, is 94,854 bytes gzipped against 125,497 for ghostty-web's. [Size](#size)
- **Lines.** ThrushCore is 6,550 lines of code, against 8,215 in xterm.js's core and 63,978 in libghostty-vt. Thrush's core, browser view and the browser's client, which holds the terminal a page shows, are 9,311 lines against 19,792 for xterm.js with its addons, and all of Thrush, from the core to the server, is 17,982. [Lines](#lines)
- **Screen checks.** Thrush and xterm under Bun matched the Node reference in all 18 conditions, and libghostty-vt in 16. Under both runtimes, the WebAssembly core ended on native ThrushCore's replay, byte for byte, in all 18. [Screens](#screens)
- **Allocations.** Thrush recorded 21 to 7,781 allocations per workload and libghostty-vt recorded 0 to 1,154. [Allocations](#allocations)

## Identical work

Every core receives the same bytes at the same grid size with a 1,000-row history limit. Each workload runs at 80 × 24 and 240 × 60 and arrives in 4 KiB chunks. No core has an app attached, so replies to queries go nowhere. Each measured pass creates a fresh terminal outside the timed region, then feeds the whole workload.

- **libghostty-vt builds the full screen.** `ghostty_terminal_vt_write` drives cells, styles, cursor, modes, both screens and history.
- **History depth doesn't change its work.** libghostty-vt drops history a whole page at a time, so with the same 1,000-row limit it kept 578 to 964 rows where the others kept 1,000. Every line still scrolls into history, and a dropped page is reused for new rows, so its whole scroll pass allocated 2 times. A separate check on the scroll workload at 80 × 24 raised its limit to 2,000 rows. It kept 1,864 rows, more than Thrush, and ran at 384 to 403 MiB/s against 388 to 407 with the 1,000-row limit. Only an unlimited history, which keeps all 64,616 lines in new pages, slowed it, to 198 to 205 MiB/s.
- **libghostty-vt did less scrolling in two conditions.** Its shell and Vim runs at 240 × 60 retained the alternate screen’s scroll region. Thrush reached 1.90× of its throughput there. [Screens](#screens)

## Method

### Cores

- **ThrushCore**, built with `swift build -c release`. `ThrushBench --workload` feeds it a `Span` of each chunk.
- **libghostty-vt 1.0.2**, built from its source release with Zig 0.17.1 and `-Doptimize=ReleaseFast`, then linked statically into `Benchmarks/comparison/ghostty.c`. The runner feeds bytes with `ghostty_terminal_vt_write` and reads the final screen through `ghostty_terminal_grid_ref`. It lifts the default scrollback byte cap so history is limited by rows alone, like the other cores.
- **@xterm/headless 6.0.0** with @xterm/addon-unicode11 0.9.0 and Unicode 11 widths active, the [pinned reference](../Tests/Fixtures/reference/README.md). `Benchmarks/comparison/javascript.mjs` runs it under Node 24.11.1 and Bun 1.4.6, and each condition counts the faster runtime. It feeds bytes through `writeSync` on the terminal's core. The public `write` queues the same bytes and parses them in 12 ms slices between timers, so the synchronous call measures parsing and screen updates in the calling process.
- **ThrushCore built for WebAssembly**, when the runner is given `--wasm`. [Wasm/build.ts](../Wasm/build.ts) builds the `thrush` package from the measured source with Embedded Swift and WebAssembly SIMD. `Benchmarks/comparison/javascript.mjs` loads `thrush/core`, the `Terminal` a server keeps, whose module leaves out the browser view's exports. It runs it under the same Node and Bun as xterm and feeds each chunk to `Terminal.write`, which copies it into the module's memory and parses it there.

### Timing

Each of 5 rounds runs every core once per workload and grid, in a freshly shuffled order, so load on a shared machine falls on all of them alike. Each run is a new process with 30 warmup passes and 3 measured passes. V8 and JavaScriptCore take 10 to 20 passes on Vim and Codex to bring the WebAssembly module up to their optimizing compilers, and after only 3 warmup passes it ran at 52–98% of its steady speed. Every core gets the same 30, which costs the native cores almost nothing. Rates come from the median wall time of the 15 measured passes. The ratio columns divide Thrush's throughput by the other core's, so a ratio below 1 means Thrush was slower. Each ratio pairs the cores within a round, which shared that round's load, and reports the median of those paired ratios with their range in parentheses. The JSON also records each round's median wall time.

### Screen checks

At the end of each run every core reports its visible rows, cursor, active screen and history depth. The runner compares them with xterm under Node, after trimming trailing spaces and clamping a cursor that is waiting to wrap to the last column. libghostty-vt's history depth is recorded but not compared, as [Identical work](#identical-work) explains. The conformance suite checks cell attributes.

The `thrush` package doesn't read its screen out, so ThrushBench and the WebAssembly runs each report the SHA-256 of their final replay instead, the bytes that redraw the whole terminal. The runner checks each WebAssembly run's against native ThrushCore's. A matching replay covers every cell, attribute, mode and history row.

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

The run used an Apple M1 Max with 10 cores, macOS 27.2.1 and Apple Swift version 6.4.2. The one-minute load average was 7 at the start and 6 at the end. Within each round the cores ran back to back. The ranges show how their relative rates varied. Two more runs within 10 minutes of this one moved each ratio to libghostty-vt by at most 0.10, each ratio to xterm by at most 9% and native ThrushCore's ratio to the WebAssembly module by at most 0.08. The scroll region at 240 × 60 ran at 0.97× and 0.99× in those runs.

| Workload | Grid | Thrush MiB/s | libghostty-vt MiB/s | xterm MiB/s | Thrush ÷ libghostty-vt | Thrush ÷ xterm |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| shell | 80 × 24 | 343 | 306 | 61 (Node) | 1.11× (1.11–1.14) | 5.60× (5.51–5.70) |
| shell | 240 × 60 | 341 | 181 | 52 (Node) | 1.89× (1.76–1.96) | 6.43× (6.25–6.87) |
| vim | 80 × 24 | 497 | 354 | 62 (Node) | 1.41× (1.34–1.41) | 7.95× (7.39–8.07) |
| vim | 240 × 60 | 451 | 236 | 35 (Bun) | 1.90× (1.84–1.99) | 12.60× (12.41–12.77) |
| codex | 80 × 24 | 304 | 273 | 68 (Node) | 1.13× (1.09–1.14) | 4.42× (4.35–4.60) |
| codex | 240 × 60 | 301 | 232 | 51 (Bun) | 1.30× (1.25–1.33) | 5.90× (5.71–6.15) |
| ascii | 80 × 24 | 1234 | 1062 | 92 (Node) | 1.16× (1.14–1.26) | 13.47× (13.38–13.88) |
| ascii | 240 × 60 | 1480 | 1178 | 121 (Bun) | 1.26× (1.23–1.36) | 12.59× (11.24–13.27) |
| sgr | 80 × 24 | 218 | 157 | 78 (Node) | 1.39× (1.36–1.45) | 2.82× (2.76–2.85) |
| sgr | 240 × 60 | 215 | 145 | 75 (Node) | 1.48× (1.42–1.53) | 2.85× (2.76–2.89) |
| wide | 80 × 24 | 358 | 348 | 87 (Node) | 1.02× (1.01–1.07) | 4.10× (3.99–4.18) |
| wide | 240 × 60 | 377 | 348 | 93 (Bun) | 1.08× (1.05–1.09) | 4.07× (3.53–4.16) |
| cursor | 80 × 24 | 223 | 175 | 47 (Bun) | 1.27× (1.26–1.28) | 4.73× (4.67–5.03) |
| cursor | 240 × 60 | 208 | 106 | 11 (Bun) | 1.97× (1.93–2.04) | 19.77× (19.25–20.06) |
| scroll | 80 × 24 | 477 | 410 | 66 (Node) | 1.13× (1.11–1.18) | 7.25× (6.88–7.39) |
| scroll | 240 × 60 | 469 | 309 | 56 (Bun) | 1.48× (1.44–1.63) | 8.43× (8.17–8.67) |
| region | 80 × 24 | 341 | 461 | 43 (Bun) | 0.74× (0.70–0.85) | 7.92× (7.43–8.02) |
| region | 240 × 60 | 343 | 346 | 33 (Bun) | 0.96× (0.91–1.01) | 10.29× (9.80–10.36) |

## WebAssembly

The same run timed ThrushCore built for WebAssembly in V8 under Node 24.11.1 and in JavaScriptCore under Bun 1.4.6. Node ÷ xterm and Bun ÷ xterm divide the module's throughput by xterm's in the same runtime, since a JavaScript server runs in one. Native ÷ Node and Native ÷ Bun divide native ThrushCore's throughput by the module's, which shows what running as WebAssembly costs.

| Workload | Grid | Node MiB/s | Bun MiB/s | Node ÷ xterm | Bun ÷ xterm | Native ÷ Node | Native ÷ Bun |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| shell | 80 × 24 | 222 | 239 | 3.65× (3.36–3.68) | 5.36× (5.25–5.57) | 1.55× (1.53–1.64) | 1.44× (1.43–1.46) |
| shell | 240 × 60 | 220 | 231 | 4.19× (4.04–4.46) | 5.37× (5.18–5.55) | 1.54× (1.46–1.59) | 1.47× (1.36–1.57) |
| vim | 80 × 24 | 369 | 423 | 5.67× (5.60–6.23) | 7.12× (6.98–7.41) | 1.37× (1.19–1.43) | 1.16× (1.10–1.18) |
| vim | 240 × 60 | 361 | 399 | 11.69× (11.30–12.18) | 11.18× (10.87–11.40) | 1.24× (1.19–1.29) | 1.13× (1.10–1.16) |
| codex | 80 × 24 | 232 | 262 | 3.37× (3.19–3.43) | 3.94× (3.75–4.14) | 1.32× (1.29–1.37) | 1.17× (1.12–1.20) |
| codex | 240 × 60 | 228 | 258 | 5.12× (5.03–5.36) | 5.01× (4.88–5.33) | 1.32× (1.27–1.34) | 1.15× (1.14–1.21) |
| ascii | 80 × 24 | 833 | 863 | 9.10× (9.03–9.27) | 12.16× (11.78–12.26) | 1.48× (1.46–1.50) | 1.42× (1.41–1.47) |
| ascii | 240 × 60 | 1017 | 1047 | 9.83× (9.54–10.48) | 8.81× (7.90–9.32) | 1.48× (1.42–1.51) | 1.42× (1.42–1.44) |
| sgr | 80 × 24 | 170 | 166 | 2.15× (2.08–2.21) | 2.85× (2.80–2.88) | 1.30× (1.28–1.33) | 1.33× (1.29–1.36) |
| sgr | 240 × 60 | 172 | 170 | 2.28× (2.21–2.34) | 2.93× (2.73–3.01) | 1.25× (1.22–1.26) | 1.27× (1.21–1.28) |
| wide | 80 × 24 | 261 | 249 | 2.98× (2.91–3.07) | 3.21× (3.07–3.30) | 1.37× (1.36–1.38) | 1.43× (1.38–1.49) |
| wide | 240 × 60 | 275 | 262 | 3.00× (2.98–3.05) | 2.83× (2.57–2.90) | 1.37× (1.30–1.38) | 1.43× (1.37–1.45) |
| cursor | 80 × 24 | 181 | 187 | 4.19× (3.98–4.26) | 3.99× (3.97–4.18) | 1.21× (1.20–1.27) | 1.19× (1.17–1.20) |
| cursor | 240 × 60 | 167 | 175 | 22.07× (21.72–22.27) | 16.52× (16.16–16.87) | 1.26× (1.20–1.28) | 1.19× (1.19–1.21) |
| scroll | 80 × 24 | 312 | 336 | 4.82× (4.65–4.99) | 5.59× (4.98–5.65) | 1.46× (1.45–1.59) | 1.42× (1.34–1.44) |
| scroll | 240 × 60 | 323 | 332 | 5.99× (5.94–6.08) | 5.93× (5.87–6.09) | 1.43× (1.40–1.46) | 1.38× (1.38–1.48) |
| region | 80 × 24 | 280 | 284 | 7.42× (7.12–7.88) | 6.60× (6.22–6.69) | 1.22× (1.17–1.27) | 1.20× (1.19–1.20) |
| region | 240 × 60 | 281 | 286 | 10.35× (9.41–10.99) | 8.61× (8.41–8.75) | 1.22× (1.15–1.25) | 1.20× (1.13–1.22) |

- **The module beat xterm in every condition in both runtimes.** Its smallest lead was 2.15× on per-cell SGR under Node and 2.83× on wide text under Bun. Its largest was on cursor addressing at 240 × 60, at 22.07× and 16.52×.
- **It ran at 65–89% of native speed.** Under Node it lost the least on cursor addressing and the scroll region, at 1.21–1.26×, and under Bun on Vim and Codex, at 1.13–1.17×. In both runtimes it lost the most on text-heavy output, the shell recording, dense ASCII, wide text and scrolling, at 1.37–1.55×.
- **JavaScriptCore ran it 5–15% faster than V8 on the recorded workloads.** On the synthetic ones the two runtimes were within 8% of each other.

## Size

The measured release imports `thrush` and loads the view's module, `thrush.wasm`, and the view's JavaScript, `index.js`, which between them hold the view and the browser's client. What it loads stands beside xterm.js with xterm's style sheet and the addons Thrush replaces, as their ESM builds ship: @xterm/xterm 6.1.0-beta.339 with @xterm/addon-fit 0.12.0-beta.335, @xterm/addon-unicode11 0.10.0-beta.333 and @xterm/addon-webgl 0.20.0-beta.332, at the versions Toy Box's web client pins, and @xterm/addon-search 0.17.0-beta.334 and @xterm/addon-web-links 0.13.0-beta.334, which an xterm.js app loads for find and links. A server imports `thrush/core`, whose module stands beside the one in ghostty-web 0.4.0-next.25, libghostty-vt built for WebAssembly with what ghostty-web's browser view reads from it. [Wasm/build.ts](../Wasm/build.ts) builds the package and minifies its JavaScript with Bun. Each file is compressed alone, with pako's gzip at level 9, as the build's check does, and with Brotli 1.2.0 at quality 11. Sizes are in bytes.

| What a page loads | Size | gzip | Brotli |
| --- | ---: | ---: | ---: |
| View module, `thrush.wasm` | 382,308 | 157,606 | 128,195 |
| View, `index.js` | 47,796 | 18,416 | 16,632 |
| **`thrush`** | **430,104** | **176,022** | **144,827** |
| `xterm.mjs` | 345,338 | 84,180 | 70,768 |
| WebGL addon, `addon-webgl.mjs` | 255,129 | 68,442 | 52,988 |
| Search addon, `addon-search.mjs` | 15,827 | 4,549 | 4,077 |
| Unicode 11 addon, `addon-unicode11.mjs` | 10,320 | 4,318 | 3,070 |
| Web links addon, `addon-web-links.mjs` | 3,173 | 1,495 | 1,291 |
| Fit addon, `addon-fit.mjs` | 2,012 | 814 | 673 |
| `xterm.css` | 7,862 | 2,709 | 2,117 |
| **xterm.js with its addons** | **639,661** | **166,507** | **134,984** |

- **A page loads 5.7% more for Thrush than for xterm.js with its addons**, 176,022 bytes gzipped against 166,507, and 7.3% more with Brotli, 144,827 against 134,984. The view's module holds the whole core and what the view asks of it, from parsing to the glyphs a frame draws, the viewport over history, find and the bytes a key sends, beside the client's state. Its JavaScript draws them with WebGL2 and turns a page's events into input.
- **The build fails a page that gzips to more than 174,650 bytes.** The goal is 166,000, what xterm.js and the addons Thrush replaces gzip to, and the build fails at 8,650 bytes over it, where kitty images take 9.0 KB above 168,000, a program's copies and waiting for a shell to draw its prompt again 0.16 KB together, fading the text a delete key erases 1.5 KB, sending fish a click on its command line 0.3 KB, a view's own cursor shape 0.17 KB, a program's pointer shapes 0.40 KB, drawing a frame without looking for URLs it won't show 0.05 KB and moving to a line's start and end with ⌘← and ⌘→ 0.10 KB, less the 5.0 KB that keeping the link finder and box drawing out of line, packing the link finder's and kitty placeholders' Unicode tables, naming a chord's key by its Unicode scalars, writing replies straight into the output buffer, mapping keys with a switch, minifying the shaders and CSS, giving the renderer private members, sharing one text decoder and reading a box glyph's arms in place win back. pako is zlib written in JavaScript, so the check compresses the same bytes on every platform and every Bun, where Bun's own gzip changes with its version.

| Module | Size | gzip | Brotli | Code | Data |
| --- | ---: | ---: | ---: | ---: | ---: |
| `thrush/core`'s module | 228,239 | 94,854 | 77,743 | 214,518 | 12,663 |
| `thrush`'s view module | 382,308 | 157,606 | 128,195 | 362,258 | 17,496 |
| ghostty-web's module, `ghostty-vt.wasm` | 423,939 | 125,497 | 99,072 | 249,176 | 171,555 |

- **`thrush/core`'s module is 24% smaller than ghostty-web's gzipped**, and 46% smaller before compression, where ghostty-web's carries 171,555 bytes of data. Thrush's module writes, resizes and replays a terminal. ghostty-web's writes and resizes too, and adds the key encoder and the screen, history and modes its JavaScript reads to draw. The view's module holds that work, the drawing and the client besides, and is 26% larger than ghostty-web's gzipped.
- **Both packages carry their modules as base64** in JavaScript, so starting a terminal fetches nothing. Base64 compresses worse than the bytes it encodes, so `thrush/core`'s `module.js`, which carries the core's module and the server's, gzips to 136,022 bytes, 34% more than the two modules, which a server reads from disk. ghostty-web's browser view carries its module the same way, and `ghostty-web.js` gzips to 197,174 bytes, where its JavaScript alone gzips to 32,472. A page loads 11% less for Thrush's view than for ghostty-web's.

Each part below is how much a module grows by holding it. Leaving `thrush_replay` out of the core's module leaves a writing-only module and measures replay. Leaving `Client.swift` out of the view's module measures the client, and what's left less the writing-only module measures the view. A module that only keeps an input buffer measures the Swift runtime and allocator, and writing is the rest.

| Part | In | Size | gzip |
| --- | --- | ---: | ---: |
| Writing: the parser, terminal, screen, control functions and width tables | Both | 188,105 | 77,110 |
| The view: input, layout, themes, the viewport, find and drawing | View | 182,041 | 75,237 |
| The client's state, which ThrushProtocol holds | View | 3,562 | 1,549 |
| Replay | Core | 31,547 | 14,070 |
| Swift runtime and allocator | Both | 8,583 | 3,627 |

- **Two exports hold 22% of the view's code.** Of the 361,245 bytes in its function bodies, `thrush_write`, with the parser and dispatch inlined into it, takes 46,876 and `thrush_frame` takes 33,844. In the core's module, `thrush_replay` takes 14,978.
- **The standard library's Unicode tables stay out.** ThrushCore measures widths and joins combining marks with its own tables, and compares and hashes text by its bytes. In Embedded Swift, `String`'s `==` and hashing link Unicode normalization, iterating `Character`s links grapheme breaking and a scalar's `properties` link the property table. Together they would add about 50,000 bytes gzipped.

## Lines

Each project's code is counted from its source, layer by layer. A line counts when it holds code, so blank lines, comments and tests don't, and neither does third-party code. A run of three or more lines that hold only numbers, such as the rows of a width table, counts as a table instead. xterm.js counts its 6.0.0 source release, the one @xterm/headless 6.0.0 is built from, checked against a pinned SHA-256 digest. Its core is every module `@xterm/headless` imports. Its browser view is every other module that `@xterm/xterm` and the addons [Size](#size) weighs import, at that release's fit 0.11.0, Unicode 11 0.9.0, WebGL 0.19.0, search 0.16.0 and web links 0.12.0, with `xterm.css`. libghostty-vt counts the files of Ghostty's own source that the debug information in the runner's build of the library names, without Zig's test blocks.

```sh
python3 Benchmarks/comparison/lines.py
```

It builds libghostty-vt as the runner does, unless the runner already has, and reads the library's debug information with macOS's `dwarfdump`. After that, it takes under a second.

| Layer | Thrush | xterm.js | libghostty-vt |
| --- | ---: | ---: | ---: |
| Core | 6,550 | 8,215 | 63,978 |
| Browser view | 2,372 | 11,577 |  |
| Metal renderer | 913 |  |  |
| Mac and iPhone views | 5,276 |  |  |
| Client | 1,229 |  |  |
| Protocol | 395 |  |  |
| Server | 1,247 |  |  |
| **Total** | **17,982** | **19,792** | **63,978** |
| Tables | 506 | 218 | 480 |

- **ThrushCore is a tenth the size of libghostty-vt and four fifths the size of xterm.js's core.** It also holds the viewport every view shares, 2,566 lines of layout, hit testing, selection, find and links, which xterm.js keeps in its browser view.
- **libghostty-vt counts more than an emulator.** Its C API is about 10,000 lines, and Kitty's graphics protocol, which Thrush leaves out, is about 4,700. Its snapshot format, which stores a terminal and restores it, is about 6,100, where Thrush's replay takes 332. Without those three, it's about 43,000 lines, six and a half times ThrushCore.
- **A browser terminal takes 2.1 times fewer lines in Thrush.** Its core, its browser view and the browser's `TerminalClient`, which holds the terminal a page shows, are 9,311 lines, against 19,792 for xterm.js's core, browser view and addons.
- **All of Thrush is smaller than xterm.js's browser terminal.** With the Metal renderer, the Mac and iPhone views, the client, the protocol and the server, Thrush is 17,982 lines.
- **Third-party code doesn't count.** xterm.js copies part of VS Code's base library into its source and imports about 13,000 lines of it, and libghostty-vt compiles simdutf, Highway and Wuffs. Thrush has none.
- **Tables hold data rather than code.** Thrush's are its character widths, the case folding find uses, the characters a link may hold and its themes' palettes. libghostty-vt generates its Unicode tables as it builds, so they aren't counted.
- **Swift, TypeScript and Zig spend different numbers of lines on the same work**, so the counts compare how much there is to read, not the effort behind it.

## Screens

libghostty-vt's screens differed on shell and Vim at 240 × 60. Both recordings were captured at 80 × 24, and Vim sets the scroll region to rows 1 to 24 (`ESC[1;24r`) on the alternate screen. When Vim leaves the alternate screen (`ESC[?1049l`), xterm and Thrush return to the normal screen's own region, so the normal screen still scrolls across all 60 rows. libghostty-vt keeps one region for both screens, so a line feed on the bottom row, below that region, doesn't scroll.

The smallest stream that shows it runs at 80 × 10:

```
ESC[?1049h ESC[1;5r ESC[?1049l ESC[10;1H a LF b
```

xterm and Thrush finish with `a` on row 9 and ` b` on row 10. libghostty-vt finishes with `ab` on row 10. At 80 × 24 the region already covers the whole screen, so all three cores agree. The affected runs do slightly less scrolling in libghostty-vt than in the other cores.

## Where Thrush spends its time

Shares of all samples in a hosted profile, with 1,526 to 4,563 samples per workload. Each of the 20 functions with the most self time in a workload belongs to at most one category. Unclassified functions and the rest of the samples account for the remainder.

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
| shell | 3,668 | 3,930 | 134 | 140 |
| vim | 5,909 | 7,781 | 1,154 | 1,154 |
| codex | 3,312 | 3,311 | 475 | 477 |
| ascii | 1,030 | 1,066 | 2 | 9 |
| sgr | 3,083 | 3,191 | 6 | 15 |
| wide | 1,030 | 1,066 | 2 | 9 |
| cursor | 24 | 24 | 0 | 0 |
| scroll | 1,030 | 1,066 | 2 | 9 |
| region | 21 | 21 | 0 | 0 |

A row allocates its cells once, on its first write. A line feed, an erase or a region scroll clears a row in place, so once the screen and 1,000 rows of history fill, steady output stops allocating. Dense ASCII, wide text and scrolling settle at 1,030 allocations at 80 × 24, one for each row the screen and history hold plus a few for the terminal itself. Cursor addressing and the scroll region stay on the screen and allocate 24 and 21 times. A row's style list allocates room for eight styles when the row's first non-default style arrives, and doubles as it fills. A row that changes style about every other cell grows it straight to the row's width, so per-cell SGR adds 2,053 allocations while its 1 MiB fills the first 1,024 rows. Vim and Codex add style lists the same way. A row's cluster table allocates on the row's first combining mark and stays when the row clears. The shell recording puts an accent on 18,634 lines and allocates 3,668 times. [Where Thrush loses time](#where-thrush-loses-time)

## Where Thrush loses time

At 80 × 24 Thrush trails libghostty-vt on the scroll region and is nearly even with it on wide text. The profile and the code trace each gap to one cost. A gap gets closed only for a gain someone would notice, as [AGENTS.md](../AGENTS.md#principles) says.

| Workload | Thrush ÷ libghostty-vt | Where Thrush loses time |
| --- | ---: | --- |
| wide | 1.02× | Decoding wide text |
| region | 0.74× | Rotating row values |

- **Decoding wide text.** Thrush decodes a run before printing it, as libghostty-vt does, and retires about 10% more instructions per pass on wide text. `TextScanner.decodeText` takes 56% of samples and the screen's print of a run 24%. The two cores are within 2% here, and Thrush leads on wide text at 240 × 60 by 1.08×.
- **Rotating row values.** Scrolling a region rotates the 64-byte `Row` values between its margins, and the memory move, `Array.rotate` and `Buffer.rotate` take 40% of samples on the scroll region. Thrush retires about 45% more instructions per pass there. libghostty-vt moves 8-byte row offsets instead. Offsets would cost the everyday workloads more than they save the region. With a table of row slots that the full screen turns as a ring and a region shifts in place, Thrush runs the scroll region at 1.07× of libghostty-vt at 80 × 24. But every other row access first looks up its slot, so scrolling slows about 7%, per-cell SGR 5%, and cursor addressing, dense ASCII and Vim 2.5% to 3.5%. Swapping rows through a span rather than moving them in blocks slows the scroll region 38%, because each swap writes both 64-byte rows and a temporary.
