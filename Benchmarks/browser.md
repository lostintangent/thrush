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

Five rounds ran on a 10-core Apple M1 Max with macOS 27.2.1. The Mac was shared with other work, with one-minute load averages of 7.5 before and after, so the numbers show where each view spends its time rather than a quiet baseline. Each value is the median over the five rounds, and a p95 is over every frame or key in them.

| Milliseconds | Chrome 153.0.8010.12 Thrush | xterm | WebKit 26.6 Thrush | xterm |
| --- | ---: | ---: | ---: | ---: |
| First frame drawn | 120 | 134 | 265 | 304 |
| Typing, key to frame, median | 2.16 | 2.98 | 3.22 | 3.64 |
| Typing, key to frame, p95 | 12.6 | 14.8 | 8.30 | 10.2 |
| Typing, frame draws in | 0.61 | 0.40 | 0.94 | 0.84 |
| shell: all at once, shown in | 34.2 | 103 | 50.5 | 167 |
| shell: paced, frame draws in, median | 1.29 | 0.77 | 0.90 | 0.78 |
| shell: paced, frame draws in, p95 | 3.03 | 1.51 | 1.63 | 2.03 |
| shell: paced, frame gap, median | 16.8 | 16.7 | 16.7 | 16.6 |
| shell: paced, last shown after | 8.21 | 8.22 | 4.80 | 20.5 |
| vim: all at once, shown in | 33.7 | 170 | 50.5 | 284 |
| vim: paced, frame draws in, median | 0.40 | 0.55 | 0.44 | 0.60 |
| vim: paced, frame draws in, p95 | 1.94 | 3.82 | 2.68 | 6.34 |
| vim: paced, frame gap, median | 16.7 | 16.4 | 16.7 | 16.7 |
| vim: paced, last shown after | 2.33 | 18.0 | 4.04 | 11.4 |
| codex: all at once, shown in | 33.8 | 117 | 50.6 | 184 |
| codex: paced, frame draws in, median | 0.45 | 0.66 | 0.60 | 0.60 |
| codex: paced, frame draws in, p95 | 1.30 | 2.14 | 1.73 | 5.09 |
| codex: paced, frame gap, median | 16.7 | 16.6 | 16.7 | 16.7 |
| codex: paced, last shown after | 14.6 | 14.0 | 16.4 | 15.2 |
| sgr: all at once, shown in | 34.1 | 1,048 | 83.6 | 2,702 |
| sgr: paced, frame draws in, median | 1.31 | 145 | 1.04 | 202 |
| sgr: paced, frame draws in, p95 | 2.62 | 172 | 2.64 | 228 |
| sgr: paced, frame gap, median | 16.7 | 155 | 16.6 | 216 |
| sgr: paced, last shown after | 6.58 | 232 | 4.58 | 805 |
| wide: all at once, shown in | 18.5 | 604 | 8,608 | 3,435 |
| wide: paced, frame draws in, median | 129 | 138 | 206 | 226 |
| wide: paced, frame draws in, p95 | 149 | 197 | 241 | 283 |
| wide: paced, frame gap, median | 135 | 148 | 211 | 226 |
| wide: paced, last shown after | 138 | 296 | 218 | 1,024 |

Thrush shows a 4 MiB burst 3 to 33 times sooner than xterm, except wide text in WebKit. Its paced frames of shell, Vim, Codex and styled output draw in 1.3 ms or less, so it keeps 60 frames a second where xterm falls to 5 or 6 on styled text. A screen of CJK and emoji it hasn't drawn before draws in 129 ms in Chrome and 206 in WebKit, about as long as xterm's 138 and 226, because Thrush rasterizes each new glyph in two inks. Its typing p95 is 8 to 13 ms against 10 to 15 for xterm, and the tail moves by several milliseconds from round to round on a shared Mac.

The view has to draw a typing frame in under 1 ms and a full 200 × 60 redraw in under 4 on the reference Mac, and this run meets both. A full redraw of styled text draws in 1.3 ms in Chrome and 1.0 in WebKit, and a typing frame in 0.61 ms in Chrome and 0.94 in WebKit. WebKit meets that bar with little room, since its five pages' typing frames came to 0.71 to 1.04 ms.

It loses time in three places:
- **Small frames:** a frame of typing or shell output draws in 0.6 to 1.3 ms, up to 0.5 ms longer than xterm's. Chrome draws Thrush's paced shell frames in about 1.3 ms while xterm's take 0.6 to 0.9, for a reason not yet found. A paced shell frame takes in about 2,200 new lines. Building their quads takes about 0.17 ms, and freeing the rows the previous frame's copy held, once the terminal recycles them, takes about 0.17 ms more.
- **New wide glyphs:** most of a new CJK screen's time is rasterizing each glyph the first time it shows. A text glyph rasterizes twice, in light ink and in dark, so that it carries the platform's own ink in either theme, as [rendering](../docs/rendering.md) explains. A CJK glyph the view hasn't drawn takes about 110 µs in Chrome and 210 in WebKit, and a fallback font's first glyph also loads the font, about 9 ms. The wide workload picks from 21,069 distinct glyphs, five pages' worth, so nearly every glyph on a screen is new, and that's the worst case. Real text repeats. The first 80 × 24 screen of a Chinese Wikipedia article brings 109 new glyphs, which draw in about 40 ms in both browsers, and each later screen about 24, which draw in 3 to 5 ms.
- **Wide text all at once in WebKit:** 8.6 s against xterm's 3.4. WebKit lets the page draw between any two messages once a frame is due. Thrush takes each message in at once, so in three of the five rounds it drew a frame of new glyphs for many of them, 56 to 129 frames of about 150 ms, and took 8.6 to 19.9 s. In the other two WebKit took most messages before it drew, and Thrush showed them all in 0.6 and 0.9 s. xterm queues what it's written and parses it in 12 ms slices, so it draws 40 to 56 frames. Chrome takes every message before it draws, so Thrush draws once in four of the five rounds and xterm 5 to 10 times.

## GPU memory

The view's GPU memory has a bar too: in Chrome, 30 views with four shown take no more than the four alone, and less than one view of xterm's WebGL renderer. These numbers come from Chrome 153 on the same Mac, at 2× in a 1720 × 1150 window, with Chrome's own memory dump of its GPU process once every view has drawn a screen of shell output in Menlo 13. Each value adds the process's IOSurfaces, Metal buffers and heap. A page shows one view that fills the window, four that share it, or 30 with four shown and the rest hidden.

| MiB | 1 view | 4 shown | 30, 4 shown |
| --- | ---: | ---: | ---: |
| Blank page | 114.7 | 115.5 | 115.3 |
| Thrush | 235.3 | 223.8 | 223.3 |
| xterm DOM | 144.4 | 144.6 | 144.5 |
| xterm WebGL | 238.6 | 267.9 | 181 |

A shown view keeps its canvas's front and back buffers at 4 bytes a device pixel, 55.8 MiB for a full-window view. Every view draws through one WebGL canvas as tall as the tallest view, and Chrome keeps a copy of it for `drawImage`, 27.9 MiB each at full window. The context, shaders, atlas and rows take about 9 MiB more. A hidden view gives up its pixels, so 30 views with four shown take what the four take alone. xterm's DOM renderer holds no canvas, because the page draws its text with everything else, and a canvas renderer can't get under it. Its WebGL renderer takes a context for each terminal, so at 30 Chrome's limit of 16 lost 14 of them, the four shown among them, so its 181 is four panes that show no terminal.
