# Benchmarks

Every benchmark checks what it measured. Recording benchmarks compare each checkpoint with the pinned reference emulator and stop at the first mismatch. Each writes a JSON report under `.build/benchmarks` that records the source revision and the machine it ran on. Reports stay out of the repository. Each page below keeps the summary numbers and the commit they measured, and hosted runs keep their reports as artifacts.

| Report | Command | What it measures |
| --- | --- | --- |
| [Comparison](comparison.md) | `python3 Benchmarks/comparison/run.py` | Nine 1 MiB recorded and synthetic workloads through ThrushCore, libghostty-vt 1.0.2 and @xterm/headless 6.0.0 at two grids, with screen checks and allocations, plus a profile from a hosted Mac |
| [Headless recordings](headless.md) | `swift run -c release ThrushBench` | Sustained ASCII, recorded shell, Vim and Codex output, bounded queues and resize |
| [Packaged app](app.md) | `scripts/benchmark-app.sh mac` or `simulator` | Shader compile, first content, warm redraws, idle, blinking and synchronized frames, then keys from the native responder to a visible echo, in the Release end-to-end test app |
| [Real PTY](pty.md) | `scripts/test-integration.sh pty` | Numbered logs through the standalone server, exit under pressure and resizes |
| [Native PTY workflows](live-workflows.md) | `python3 Tests/E2E/launch.py --help` | Native Shell, Vim, Codex, lifecycle and recovery over real PTYs |
