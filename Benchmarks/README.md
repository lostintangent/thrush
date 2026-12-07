# Benchmarks

Every benchmark checks what it measured. Recording benchmarks compare each checkpoint with the pinned reference emulator and stop at the first mismatch. Each writes a JSON report under `.build/benchmarks` that records the source revision and the machine it ran on. Reports stay out of the repository. Each page below keeps today's summary numbers, and hosted runs keep their reports as artifacts.

| Report | Command | What it measures |
| --- | --- | --- |
| [Comparison](comparison.md) | `python3 Benchmarks/comparison/run.py --wasm Wasm/out/package` | Nine 1 MiB recorded and synthetic workloads through ThrushCore, libghostty-vt 1.0.2 and @xterm/headless 6.0.0 at two grids, and through ThrushCore built for WebAssembly under Node and Bun, with screen checks and allocations, plus a profile from a hosted Mac, what a page loads for the browser view beside xterm.js, and each project's lines of code, layer by layer |
| [Headless recordings](headless.md) | `swift run -c release ThrushBench` | Sustained ASCII, recorded shell, Vim, Codex and Claude Code output, bounded queues, resize, replay, a styled screen's drawing, drags by word and by long press, find as a person types and as output streams, jumps between a shell's commands, the text a screen reader reads, a 10 MB OSC 52 copy while a reader holds the terminal, a build log's bells and notifications, and the local addresses a client lists as output streams |
| [Browser view](browser.md) | `scripts/benchmark-browsers.sh` | The browser view beside xterm.js with its WebGL and Unicode 11 addons in Chromium and WebKit: the first frame, typing from key to echo, and the frames of five 4 MiB workloads paced and all at once, wide text drawn new among them |
| [Thrush for Mac](app.md) | `scripts/bench-app.sh` | Every tab and split motion, divider drag and window resize in Thrush for Mac, played at real speed, with each frame's main-thread work against the 8.3 ms bar and the frames the display showed twice |
