# Benchmarks

Every benchmark checks what it measured. Recording benchmarks compare each checkpoint with the pinned reference emulator and stop at the first mismatch. Each writes a JSON report under `.build/benchmarks` that records the source revision and the machine it ran on. Reports stay out of the repository. Each page below keeps today's summary numbers, and hosted runs keep their reports as artifacts.

| Report | Command | What it measures |
| --- | --- | --- |
| [Comparison](comparison.md) | `python3 Benchmarks/comparison/run.py --wasm Wasm/out/package` | ThrushCore beside libghostty-vt and @xterm/headless on nine 1 MiB workloads, natively and as WebAssembly, with a profile, what a page loads and each project's lines of code |
| [Headless recordings](headless.md) | `swift run -c release ThrushBench` | What ThrushCore takes for everything it does, from recorded output and resizes to replays, find and images |
| [Browser view](browser.md) | `scripts/benchmark-browsers.sh` | The browser view beside xterm.js in Chromium and WebKit: its first frame, typing and heavy output |
