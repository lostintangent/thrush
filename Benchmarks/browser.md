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

Five rounds ran on a 10-core Apple M1 Max with macOS 27.2.1. The Mac was shared with other work, with one-minute load averages of 24 before and after, so the numbers show where each view spends its time rather than a quiet baseline. Each value is the median over the five rounds, and a p95 is over every frame or key in them.

| Milliseconds | Chrome 153.0.8010.12 Thrush | xterm | WebKit 26.6 Thrush | xterm |
| --- | ---: | ---: | ---: | ---: |
| First frame drawn | 109 | 132 | 245 | 298 |
| Typing, key to frame, median | 2.06 | 2.66 | 3.32 | 2.61 |
| Typing, key to frame, p95 | 11.2 | 15.5 | 6.90 | 8.04 |
| Typing, frame draws in | 0.78 | 0.41 | 1.02 | 0.64 |
| shell: all at once, shown in | 33.9 | 101 | 49.1 | 151 |
| shell: paced, frame draws in, median | 1.47 | 0.74 | 0.82 | 0.76 |
| shell: paced, frame draws in, p95 | 2.81 | 1.76 | 1.42 | 1.80 |
| shell: paced, frame gap, median | 16.7 | 16.7 | 16.7 | 16.7 |
| shell: paced, last shown after | 9.93 | 9.62 | 8.66 | 20.3 |
| vim: all at once, shown in | 33.7 | 167 | 49.8 | 284 |
| vim: paced, frame draws in, median | 0.49 | 0.51 | 0.39 | 0.58 |
| vim: paced, frame draws in, p95 | 2.18 | 3.78 | 1.76 | 6.83 |
| vim: paced, frame gap, median | 16.7 | 16.7 | 16.7 | 16.4 |
| vim: paced, last shown after | 3.08 | 17.8 | 3.78 | 13.6 |
| codex: all at once, shown in | 33.9 | 102 | 50.6 | 184 |
| codex: paced, frame draws in, median | 0.55 | 0.74 | 0.36 | 0.54 |
| codex: paced, frame draws in, p95 | 1.35 | 1.98 | 2.22 | 4.26 |
| codex: paced, frame gap, median | 16.7 | 16.6 | 16.7 | 16.7 |
| codex: paced, last shown after | 14.5 | 16.2 | 13.1 | 15.6 |
| sgr: all at once, shown in | 50.8 | 1,635 | 67.4 | 2,785 |
| sgr: paced, frame draws in, median | 1.96 | 139 | 1.12 | 192 |
| sgr: paced, frame draws in, p95 | 3.35 | 171 | 1.54 | 228 |
| sgr: paced, frame gap, median | 16.7 | 148 | 16.7 | 201 |
| sgr: paced, last shown after | 9.38 | 178 | 7.76 | 406 |
| wide: all at once, shown in | 17.7 | 583 | 17,206 | 3,218 |
| wide: paced, frame draws in, median | 121 | 128 | 209 | 220 |
| wide: paced, frame draws in, p95 | 146 | 192 | 224 | 283 |
| wide: paced, frame gap, median | 129 | 136 | 215 | 225 |
| wide: paced, last shown after | 131 | 264 | 224 | 972 |

Thrush shows a 4 MiB burst 3 to 40 times sooner than xterm, except wide text in WebKit. Its paced frames of shell, Vim, Codex and styled output draw in 2 ms or less, so it keeps 60 frames a second where xterm falls to 5 to 7 on styled text. A screen of CJK and emoji it hasn't drawn before draws in 121 ms in Chrome and 209 in WebKit, about as long as xterm's 128 and 220, because Thrush rasterizes each new glyph in two inks. Its typing p95 is 7 to 11 ms against 8 to 16 for xterm, and the tail moves by several milliseconds from round to round on a loaded Mac.

That meets [R9](../docs/plan.md)'s bars on this Mac. A full 200 × 60 redraw of styled text draws in 2.0 ms in Chrome and 1.1 in WebKit, under 4, and a typing frame in 0.78 ms in Chrome, under 1. In WebKit a page's typing frames settle near 0.3 ms or near 0.7 on this loaded Mac, so the table's five pages can't place the median. A longer run took turns between this view and the one before it drew text in two inks, 30 pages each with 150 keys apiece, in one WebKit. Its typing frame's median came to 0.56 ms, against 0.40 before, because more of its pages settled near 0.7. Pages that settled alike match, 0.30 ms against 0.30 near 0.3, and 0.68 against 0.70 near 0.7.

It loses time in three places:
- **Small frames:** a frame of typing or shell output draws in 0.8 to 1.5 ms, up to 0.7 ms longer than xterm's. Chrome draws Thrush's paced shell frames in about 1.5 ms while xterm's take 0.6 to 0.9, for a reason not yet found. A paced shell frame takes in about 2,200 new lines. Building their quads takes about 0.17 ms, and freeing the rows the previous frame's snapshot held, once the terminal recycles them, takes about 0.17 ms more.
- **New wide glyphs:** most of a new CJK screen's time is rasterizing each glyph the first time it shows. A text glyph rasterizes twice, in light ink and in dark, so that it carries the platform's own ink in either theme, as [rendering](../docs/rendering.md) explains. A CJK glyph the browser view hasn't drawn takes about 110 µs in Chrome and 210 in WebKit, where Core Text rasterizes each ink on its own. The Mac view's atlas pays Core Text the same way, about 100 µs for a new CJK glyph in one ink and 160 in both, against 33 for a glyph Core Text has drawn before. It draws an emoji once, since its colors are its own, in about 170 µs. A fallback font's first glyph also loads the font, about 9 ms in the browsers and 3 natively. The wide workload picks from 21,069 distinct glyphs, five pages' worth, so nearly every glyph on a screen is new, and that's the worst case. Real text repeats. Bash's Chinese man page uses 748 distinct characters, and the first 2.5 MB of *Dream of the Red Chamber* uses 4,271. The first screen of Chinese Wikipedia's article on the novel brings 109 new glyphs at 80 × 24, or on a 45 × 30 phone grid at 3×, and a screen of that many draws in about 40 ms in both browsers. At 200 × 60 it brings 769, and a screen of that many draws in 180 to 190 ms. Each later 80 × 24 screen brings about 24 new glyphs, 3 to 5 ms.
- **Wide text all at once in WebKit:** 17.2 s against xterm's 3.2. WebKit lets the page draw between any two messages once a frame is due. Thrush takes each message in at once, so in three of the five rounds it drew a frame of new glyphs for nearly every one, 108 to 136 frames of about 155 ms. In the other two WebKit took most messages before it drew, and Thrush showed them all in 0.8 and 3.6 s. xterm queues what it's written and parses it in 12 ms slices, so it draws 33 to 57 frames. Chrome takes every message before it draws, so Thrush draws once and xterm 6 or 7 times.

## GPU memory

[R9](../docs/plan.md) holds the browser view's GPU memory to a bar too. These numbers come from Chrome 153 on the same Mac, at 2× in a 1720 × 1150 window, with Chrome's own memory dump of its GPU process once every view has drawn a screen of shell output in Menlo 13. Each value adds the process's IOSurfaces, Metal buffers and heap. A page shows one view that fills the window, four that share it, or 30 with four shown and the rest hidden.

| MiB | 1 view | 4 shown | 30, 4 shown |
| --- | ---: | ---: | ---: |
| Blank page | 114.7 | 115.5 | 115.3 |
| Thrush | 235.3 | 223.8 | 223.3 |
| xterm DOM | 144.4 | 144.6 | 144.5 |
| xterm WebGL | 238.6 | 267.9 | 181 |

A shown view keeps its canvas's front and back buffers at 4 bytes a device pixel, 55.8 MiB for a full-window view. Every view draws through one WebGL canvas as tall as the tallest view, and Chrome keeps a copy of it for `drawImage`, 27.9 MiB each at full window. The context, shaders, atlas and rows take about 9 MiB more. A hidden view gives up its pixels, so 30 views with four shown take what the four take alone. xterm's DOM renderer holds no canvas, because the page draws its text with everything else, and a canvas renderer can't get under it. Its WebGL renderer takes a context for each terminal, so at 30 Chrome's limit of 16 lost 14 of them, the four shown among them, so its 181 is four panes that show no terminal.
