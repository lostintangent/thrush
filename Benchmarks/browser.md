# Measuring the browser view

`scripts/benchmark-browsers.sh` times Thrush's browser view beside xterm.js with its WebGL and Unicode 11 addons, at the versions Toy Box's web client pins, in Chromium and in WebKit, which stands in for Safari. It times the package `Wasm/build.ts` writes, so build that first.

```sh
(cd Wasm && bun build.ts)
scripts/benchmark-browsers.sh
scripts/benchmark-browsers.sh --rounds 1 webkit
```

Each round opens each terminal in a fresh page, 1720 × 1080 at 2×, with a 200 × 60 grid in Menlo 13, and the two terminals take turns going first. The page counts a frame from every WebGL draw call and animation frame, so neither terminal needs a hook of its own.

- **First frame:** how long after the page starts to load the terminal shows a 64 KiB screen of a shell's output, both when its frame ends and when the GPU has finished it.
- **Typing:** 60 keys, each from its key event to the end of the frame that shows its echo, which the page writes back at once, and how long that frame drew.
- **Heavy output:** five of [the comparison's](comparison.md) workloads, shell, Vim, Codex, styled text and wide text, each repeated whole to at least 4 MiB. Each arrives in 16 KiB messages, or up to the end of a synchronized update open there, as a program writes one whole. First it arrives at 8 MB/s, faster than a shell's output reaches a page, and the benchmark times how long each frame draws, how far apart frames are, and how long after the last message its frame ends. The wide workload's frames draw CJK and emoji the terminal hasn't drawn before, because the paced run goes first. Then it arrives all at once, and the benchmark times how long the terminal takes to show it all.

A run fails if a page throws or a key's echo never shows. The comparison checks that the cores end each workload on the same screen, and the browser view's pixel tests check what it draws, so this benchmark only times them. Each run writes `.build/benchmarks/browser.json` with the commit, the machine, the load average before and after, and every sample.

## Recorded measurements

Five rounds ran on a 10-core Apple M1 Max with macOS 27.2.1. The Mac was shared with other work, with one-minute load averages of 279 before and 179 after, so the numbers show where each view spends its time rather than a quiet baseline. Each value is the median over the five rounds, and a p95 is over every frame or key in them.

| Milliseconds | Chrome 153.0.8010.12 Thrush | xterm | WebKit 26.6 Thrush | xterm |
| --- | ---: | ---: | ---: | ---: |
| First frame drawn | 124 | 176 | 262 | 318 |
| Typing, key to frame, median | 0.94 | 0.87 | 1.58 | 1.12 |
| Typing, key to frame, p95 | 7.77 | 15.4 | 3.84 | 8.84 |
| Typing, frame draws in | 0.24 | 0.15 | 0.32 | 0.28 |
| shell: all at once, shown in | 34.2 | 101 | 51.0 | 201 |
| shell: paced, frame draws in, median | 0.96 | 0.64 | 0.98 | 0.78 |
| shell: paced, frame draws in, p95 | 1.11 | 1.09 | 1.72 | 1.95 |
| shell: paced, frame gap, median | 16.7 | 16.7 | 16.6 | 16.6 |
| shell: paced, last shown after | 9.48 | 9.04 | 4.20 | 16.7 |
| vim: all at once, shown in | 17.3 | 184 | 49.1 | 301 |
| vim: paced, frame draws in, median | 0.29 | 0.50 | 0.34 | 0.62 |
| vim: paced, frame draws in, p95 | 0.88 | 3.77 | 1.36 | 6.30 |
| vim: paced, frame gap, median | 16.7 | 16.6 | 16.7 | 16.2 |
| vim: paced, last shown after | 4.36 | 18.1 | 12.6 | 14.4 |
| codex: all at once, shown in | 34.1 | 117 | 49.2 | 216 |
| codex: paced, frame draws in, median | 0.28 | 0.54 | 0.32 | 0.56 |
| codex: paced, frame draws in, p95 | 0.99 | 2.15 | 1.71 | 4.48 |
| codex: paced, frame gap, median | 16.7 | 16.6 | 16.7 | 16.6 |
| codex: paced, last shown after | 15.3 | 12.6 | 13.8 | 14.7 |
| sgr: all at once, shown in | 34.6 | 2,068 | 66.9 | 3,071 |
| sgr: paced, frame draws in, median | 1.06 | 151 | 1.16 | 222 |
| sgr: paced, frame draws in, p95 | 1.41 | 186 | 1.52 | 272 |
| sgr: paced, frame gap, median | 16.7 | 157 | 16.7 | 231 |
| sgr: paced, last shown after | 7.52 | 180 | 6.84 | 752 |
| wide: all at once, shown in | 17.9 | 783 | 6,958 | 3,985 |
| wide: paced, frame draws in, median | 80.9 | 144 | 76.5 | 256 |
| wide: paced, frame draws in, p95 | 103 | 208 | 107 | 340 |
| wide: paced, frame gap, median | 88.3 | 152 | 79.6 | 270 |
| wide: paced, last shown after | 90.3 | 555 | 75.3 | 1,499 |

Thrush shows a 4 MiB burst 3 to 60 times sooner than xterm, except wide text in WebKit. Its paced frames of shell, Vim, Codex and styled output draw in about a millisecond, so it keeps 60 frames a second where xterm falls to 4 to 6 on styled text. A screen of CJK and emoji it hasn't drawn before draws in about 80 ms in both browsers, against 144 and 256 for xterm. Its typing p95 is 4 to 8 ms against 9 to 15 for xterm, and the tail moves by several milliseconds from round to round on a loaded Mac.

That meets [R9](../docs/plan.md)'s bars on this Mac. A typing frame draws in 0.24 ms in Chrome and 0.32 in WebKit, under 1 ms, and a full 200 × 60 redraw of styled text in 1.1 and 1.2 ms, under 4.

It loses time in three places:
- **Small frames:** a frame of typing or shell output draws in 0.2 to 1 ms, up to 0.3 ms longer than xterm's. In some rounds Chrome draws Thrush's paced shell frames in about 2 ms while xterm's hold near 0.65, for a reason not yet found. A paced shell frame takes in about 2,200 new lines. Building their quads takes about 0.17 ms, and freeing the rows the previous frame's snapshot held, once the terminal recycles them, takes about 0.17 ms more.
- **New wide glyphs:** most of a new CJK screen's 80 ms is rasterizing each glyph the first time it shows, and Core Text charges every view the same. With load averages near 50, a CJK glyph the browser view hasn't drawn takes about 77 µs in both browsers, and an emoji 170 to 190. Rasterizing them as the Mac view's atlas does, with a `CTLine` each into a 2× bitmap, takes 73 to 77 µs and 170 to 200, against 14 for a glyph Core Text has drawn before. A fallback font's first glyph also loads the font, about 9 ms in the browsers and 3 natively. The wide workload picks from 21,069 distinct glyphs, five pages' worth, so nearly every glyph on a screen is new, and that's the worst case. Real text repeats. Bash's Chinese man page uses 748 distinct characters, and the first 2.5 MB of *Dream of the Red Chamber* uses 4,271. The first screen of Chinese Wikipedia's article on the novel brings 109 new glyphs at 80 × 24, or on a 45 × 30 phone grid at 3×, and the browser view draws it in 22 to 28 ms, where Core Text alone takes 12 to 20. At 200 × 60 it brings 769, drawn in 67 to 72 ms against Core Text's 58 to 69. Each later 80 × 24 screen brings about 24 new glyphs, a couple of milliseconds.
- **Wide text all at once in WebKit:** 7.0 s against xterm's 4.0. WebKit lets the page draw between any two messages once a frame is due. Thrush takes each message in at once, so it draws a frame of new glyphs for nearly every one, 101 to 172 frames of about 40 ms. xterm queues what it's written and parses it in 12 ms slices, so it draws 40 to 57 frames. Chrome usually takes every message before it draws, so both views draw once or a few times.

## GPU memory

[R9](../docs/plan.md) holds the browser view's GPU memory to a bar too. These numbers come from Chrome 153 on the same Mac, at 2× in a 1720 × 1150 window, with Chrome's own memory dump of its GPU process once every view has drawn a screen of shell output in Menlo 13. Each value adds the process's IOSurfaces, Metal buffers and heap. A page shows one view that fills the window, four that share it, or 30 with four shown and the rest hidden.

| MiB | 1 view | 4 shown | 30, 4 shown |
| --- | ---: | ---: | ---: |
| Blank page | 114.7 | 115.5 | 115.3 |
| Thrush | 235.3 | 223.8 | 223.3 |
| xterm DOM | 144.4 | 144.6 | 144.5 |
| xterm WebGL | 238.6 | 267.9 | 181 |

A shown view keeps its canvas's front and back buffers at 4 bytes a device pixel, 55.8 MiB for a full-window view. Every view draws through one WebGL canvas as tall as the tallest view, and Chrome keeps a copy of it for `drawImage`, 27.9 MiB each at full window. The context, shaders, atlas and rows take about 9 MiB more. A hidden view gives up its pixels, so 30 views with four shown take what the four take alone. xterm's DOM renderer holds no canvas, because the page draws its text with everything else, and a canvas renderer can't get under it. Its WebGL renderer takes a context for each terminal, so at 30 Chrome's limit of 16 lost 14 of them, the four shown among them, so its 181 is four panes that show no terminal.
