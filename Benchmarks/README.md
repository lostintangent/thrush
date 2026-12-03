# Benchmarks

Every benchmark checks what it measured. Recording benchmarks compare each checkpoint with the pinned reference emulator and stop at the first mismatch. Each writes a JSON report under `.build/benchmarks` that records the source revision and the machine it ran on. Reports stay out of the repository. Each page below keeps the summary numbers and the commit they measured, and hosted runs keep their reports as artifacts.

| Report | Command | What it measures |
| --- | --- | --- |
| [Comparison](comparison.md) | `python3 Benchmarks/comparison/run.py --wasm Wasm/out/package` | Nine 1 MiB recorded and synthetic workloads through ThrushCore, libghostty-vt 1.0.2 and @xterm/headless 6.0.0 at two grids, and through ThrushCore built for WebAssembly under Node and Bun, with screen checks and allocations, plus a profile from a hosted Mac and what a page loads for the browser view beside xterm.js |
| [Headless recordings](headless.md) | `swift run -c release ThrushBench` | Sustained ASCII, recorded shell, Vim and Codex output, bounded queues, resize, replay, a styled screen's drawing, drags by word and by long press, and the text a screen reader reads |
| [Browser view](browser.md) | `scripts/benchmark-browsers.sh` | The browser view beside xterm.js with its WebGL and Unicode 11 addons in Chromium and WebKit: the first frame, typing from key to echo, and the frames of five 4 MiB workloads paced and all at once, wide text drawn new among them |
| [Packaged app](app.md) | `scripts/benchmark-app.sh mac` or `simulator` | Shader compile, first content, warm redraws, idle, blinking and synchronized frames, then keys from the native responder to a visible echo and, on iPhone, the screen riding the keyboard, in the Release end-to-end test app |
