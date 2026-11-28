# Benchmarks

Every benchmark checks what it measured. Recording benchmarks compare each checkpoint with the pinned reference emulator and stop at the first mismatch. Each writes a JSON report under `.build/benchmarks` that records the source revision and the machine it ran on. Reports stay out of the repository. Each page below keeps the summary numbers and the commit they measured, and hosted runs keep their reports as artifacts.

| Report | Command | What it measures |
| --- | --- | --- |
| [Comparison](comparison.md) | `python3 Benchmarks/comparison/run.py` | Nine 1 MiB recorded and synthetic workloads through ThrushCore, libghostty-vt 1.0.2 and @xterm/headless 6.0.0 at two grids, with screen checks and allocations, plus a profile from a hosted Mac |
| [Headless recordings](headless.md) | `swift run -c release ThrushBench` | Sustained ASCII, recorded shell, Vim and Codex output, bounded queues and resize |
| [Mac rendering](rendering.md#mac-measurement) | `.build/e2e/mac/Thrush.app/Contents/MacOS/ThrushE2E --benchmark .build/benchmarks/render.json` | Shader compile, first content, warm redraws, theme switches and idle frames in the packaged Mac app |
| [iPhone simulator rendering](rendering.md#iphone-simulator-measurement) | `Tests/E2E/benchmark-simulator.sh "$udid" .build/e2e/simulator/Thrush.app .build/benchmarks/render-simulator.json` | The same Release workload and an actual UIKit background transition |
| [Native input](interactions.md) | `bun Tests/E2E/peers/interaction-peer.ts .build/e2e/mac/Thrush.app .build/benchmarks/interactions.json` | Composition, paste and keys from the native responder to the socket and back |
| [Real PTY](pty.md) | `scripts/check-pty.sh` | Numbered logs through the standalone server, exit under pressure and resizes |
| [Native PTY workflows](live-workflows.md) | `python3 Tests/E2E/launch.py --help` | Native Shell, Vim, Codex, lifecycle and recovery over real PTYs |

Build the end-to-end test app with `scripts/build-app.sh e2e mac` before the rendering and input benchmarks. Run them from a logged-in, unlocked graphical session, since a locked display returns no presentation timestamps.
