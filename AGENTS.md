# Thrush

Thrush is a general-purpose Swift terminal for macOS and iOS apps. [docs/plan.md](docs/plan.md) is the source of truth for requirements, the ontology, contracts and budgets. When work changes a decision the plan records, update the plan in the same change.

## Subsystems

Thrush is built from three things: the terminal, the view and the session. ThrushCore holds the terminal whole, and every part of the view and the session that's the same on every platform. Each platform brings the rest.

- **The terminal** turns a program's output into a screen, and answers the program's queries.
- **The view** shows the terminal to the user and takes what they do. The core holds input, which turns a key, paste or click into the bytes the program expects, and the viewport, the user's window onto the screen. Each platform brings its events, its renderer and VoiceOver.
- **The session** keeps the terminal in step with a program, through the app's transport or a WebSocket to a server. The core holds replay, which brings a session's terminal to the server's state when it attaches, and ThrushProtocol holds the decisions both ends make. Each platform brings its transport.

Together they run four flows.

| Flow | Path | What happens |
| --- | --- | --- |
| Output | program → Session → Parser → Terminal → Renderer → pixels | The session reads a program's bytes. The parser splits them into text and control functions, the terminal prints the text and performs each function, and the renderer draws the rows the view shows. |
| Input | user → View → Input → Session → program | A platform's view turns a user's keys, text, pastes and clicks into a `Terminal.Input`. Input encodes it as the bytes the program expects, from the modes its output set, and the session writes them. The terminal's replies to a program's queries go back the same way. |
| Reading | user → View → Viewport → Renderer → pixels | A user scrolls through history, selects and copies text, follows links and listens with VoiceOver. The core's viewport decides which rows show, and none of it reaches the program. When a program reports the mouse, its clicks and scrolls become input instead, and so do scrolls on the alternate screen. |
| Replay | Terminal → Replay → Session | A server keeps a terminal for each shell. When a session attaches, the server sends the bytes that redraw that terminal, history and modes included, and the session takes them through its own output flow. |

The terminal is a state machine with two parts inside it. The parser is a small state machine of its own. Its state is where it is in a sequence, and it reads bytes until it has a run of text or a complete control function. The screen isn't a machine. It's the grid the terminal edits, the cells in rows, the cursor, margins, tab stops, history, links and both buffers. The terminal holds everything else a program sets, such as modes, the pen, character sets, colors and the title. It pulls each token from the parser and prints the text on the screen or performs the function. Each is one transition, which updates the terminal's own state, its screen or both, and may produce a reply. The screen's cells and cursor change through five operations, print, move, scroll, shift and erase, and only a resize, a switch of buffers or a reset rebuilds the grid as a whole. Functions set the rest, such as margins, directly. So the screen never sees an escape sequence. Input, the viewport and replay only read the terminal's state, and the core knows nothing of sockets, native views or drawing.

- [`Sources/ThrushCore`](Sources/ThrushCore) is the headless emulator. It uses only the standard library, so it also ships as WebAssembly. [The emulator design](docs/emulator.md) explains it.
  - [`Parser/`](Sources/ThrushCore/Parser) finds where text ends and where a control function starts and ends, across any split, and how many columns each character takes.
  - [`Terminal.swift`](Sources/ThrushCore/Terminal.swift) and [`Functions/`](Sources/ThrushCore/Functions) perform each control function, with the pen, modes, colors, character sets, links and copies it sets.
  - [`Screen/`](Sources/ThrushCore/Screen) holds the cells, rows, cursor, margins, history and both buffers, and resizes them.
  - [`Input/`](Sources/ThrushCore/Input) turns a key, paste or click into the bytes a program expects, from the modes its output set.
  - [`Replay.swift`](Sources/ThrushCore/Replay.swift) turns a terminal into the bytes that redraw it exactly.
  - [`Viewport/`](Sources/ThrushCore/Viewport) is the user's window onto the grid, the layout and hit testing behind every renderer. It lays out which rows show over history, where the grid falls in a canvas's pixels and the quads each row draws, box drawing and the theme's colors included, and when a blink or held synchronized output next changes the picture. It hit-tests points against that layout, so a press finds a cell or a link, URLs found in plain text included, and becomes a selection, a link to open or a report for a program that tracks the pointer. It keeps the user's scroll, selection, find and press, and reads the emulator only through a snapshot. [Scrolling](docs/design/scrolling.md) explains the viewport.
- [`Sources/ThrushProtocol`](Sources/ThrushProtocol) holds both ends of [the protocol](docs/protocol.md) as state machines, `SessionState` for a client's session and `HostState` for a server's shells. Each hears an event and returns the actions to perform, and touches no socket, timer or terminal, so the native and browser sessions, `ThrushServer` and `TerminalHost` all decide the same way.
- [`Sources/Thrush`](Sources/Thrush) is the library an app imports.
  - [`Session/`](Sources/Thrush/Session) attaches a terminal to a program through the app's transport or a WebSocket, and resumes it when a WebSocket reattaches. [The protocol](docs/protocol.md) and [the session lifecycle](docs/design/lifecycle.md) explain it.
  - [`Renderer/`](Sources/Thrush/Renderer) draws the core's quads with Metal, from measuring the font and rasterizing glyphs to frame pacing and measurement. [Rendering](docs/rendering.md) explains it.
  - [`View/`](Sources/Thrush/View) holds `TerminalView`, its canvas and the Metal view, which shows the terminal through the core's viewport.
  - [`macOS/`](Sources/Thrush/macOS) and [`iOS/`](Sources/Thrush/iOS) adapt each platform. Their native views turn keys, text, gestures and scrolls into the terminal's input and the viewport's scrolls, and give VoiceOver its text. [Thrush on Mac and iPhone](docs/design/README.md) shows them.
- [`Sources/ThrushServer`](Sources/ThrushServer) runs each shell in a pseudoterminal and serves it over [the protocol](docs/protocol.md).
- [`Wasm`](Wasm) packages ThrushCore and ThrushProtocol as WebAssembly, with the browser's WebGL `TerminalView` and its `TerminalSession`, and a `TerminalHost` for JavaScript servers. [`examples/swiftui`](examples/swiftui) is the sample app.
- [`Tests`](Tests) and [`Benchmarks`](Benchmarks) hold the checks [Testing Thrush](docs/testing.md) describes.

## Principles

- The `ThrushCore` and `ThrushProtocol` targets use only the Swift standard library. No Foundation, Darwin or third-party code. The Wasm build keeps it that way, because Embedded Swift for WASI has no Foundation or Darwin.
- Add terminal behavior only when a named workflow or its recording needs it.
- Every new operation lands with its correctness checkpoint and its `ThrushBench` workload in the same change.
- ThrushCore is fast, correct and simple, and none of them is traded for another. The simplest, clearest design is the goal, and code that plain is also code people can learn from. Get speed from structure a reader would recognize, such as text runs, flat rows, a ring buffer and a table-driven parser, never from awkward or surprising code. Keep the few low-level techniques in the files [the emulator design](docs/emulator.md) names, explained where they live.
- A change that slows any ThrushBench workload doesn't land without the lead's agreement. A change that makes the core simpler may cost up to 2% on any workload. Make the core faster only for a gain someone would notice, not a marginal one, and keep a technique worth more than 2% behind one name.
- Reference expectations come from outside Thrush. Never generate a fixture's expected output with Thrush itself.
- The workflows Thrush serves define what's correct. A pinned reference emulator is an independent witness and nothing more, and the conformance harness lists every case where Thrush differs from it with the reason. Only the tooling that runs it, under `Tests/Fixtures/reference` and the scripts that drive it, names it. The comparison benchmark names the cores it measures. Code, tests and docs describe terminal behavior in their own terms, and code follows [the emulator design](docs/emulator.md) rather than another project's structure.
- Every noun earns its place. Use one word per concept across the API, code, docs and UI. Name a type with a public noun, a term [the emulator design](docs/emulator.md) defines, or a mechanism a reader already knows, such as a parser, renderer or scroll view. A new noun needs the lead's agreement.
- Build and test from the command line. There is no checked-in Xcode project.
- The sample app in `examples/swiftui` shows the integration the README documents, and the integration and end-to-end tests build on it. Keep it to what an app needs, with no demo polish.
- Write plans, specs, designs and reviews as Markdown. Docs are durable and concise, and describe Thrush as it is today, never as a log of what changed. History, commits and earlier numbers included, belongs in commit messages. Never use `.brief` files. Visuals such as SVG or PNG mockups live beside the Markdown that explains them.

## Naming

The product is Thrush. The folder, the GitHub repo and anything path-like are lowercase `thrush`.

Thrush serves Mac and iPhone apps, and the iPad isn't a target. The platform folders name the OS, `macOS` and `iOS`, and the types in them name the device they're built for, such as `MacTerminalInput` and `PhoneTerminalInput`.

## Shipping a change

- Work on `main` in small commits. Stage only the paths you own, because teammates share this working tree.
- Before committing, run the build, the unit tests and the tests below for what you changed.
- Benchmark reports stay out of the repository. Runs write them under `.build/benchmarks`, with the revision they measured. The [benchmark pages](Benchmarks/README.md) keep only today's summary numbers.
- Dogfood a change to what a view draws, how it lays out or how it takes input before you ask for review. Run it where people will: the sample app on the Mac, the iPhone Simulator in both orientations with the keyboard up and down, or Chrome and Safari for the browser view. Do what a person would with it, such as typing, scrolling, selecting, turning the phone or opening a link, in a shell, Vim or Codex. Attach screenshots or a short recording, and say what you tried and what you couldn't check. A fix also adds the core unit test that would have caught its bug, or a view test only when the bug broke a happy path.
- Commit messages use the imperative mood and end with the Copilot trailers.
- Release notes tell a short story of what people using a Thrush app will notice: one opening sentence, the key new features, then the fixes, each in a line or two. Leave out installation, which the README covers, and testing, implementation details and anything not yet checked.

## Testing

Put logic in ThrushCore wherever it can live, and prove it there with unit tests, conformance and ThrushBench. Each renderer's pixels are proved offscreen and its speed by headless frame benchmarks. Each client, Mac, iPhone and the browser, keeps a few end-to-end smoke tests of its happy paths, and the agent who makes a change dogfoods it. A test earns its place by catching what none of those would, so don't add one that repeats another's proof. [Testing Thrush](docs/testing.md) covers what each check catches and how to run it.

Run from the repository root. Use the full Xcode toolchain for the Swift Testing macros. This setting applies to the current shell.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift build
swift test
```

Then run what covers your change. CI runs the unit and integration tests and ThrushBench on every push.

| When you change | Run |
| --- | --- |
| ThrushCore, or a recording the comparison plays | `scripts/sync-conformance.sh` and `swift run -c release ThrushBench`, and `python3 Benchmarks/comparison/run.py` before and after |
| The session, the WebSocket transport or `ThrushServer` | `scripts/test-integration.sh`, or name its `websocket`, `workflows` or `pty` part |
| The public API or the sample | `scripts/test-integration.sh sample` |
| The views, the renderer or input | `scripts/test-ios.sh`, then dogfood it as [shipping a change](#shipping-a-change) describes |
| The WebAssembly package | `scripts/test-wasm.sh` |
| The browser view, or the renderer it matches | `scripts/test-wasm.sh`, then `scripts/test-browsers.sh` |

`scripts/sync-conformance.sh --write` regenerates the conformance cases after the reference or a recording changes. See [the shell and Vim fixture reference](Tests/Fixtures/reference/shell-and-vim/README.md).

The Release benchmark writes `.build/benchmarks/headless.json`. See [headless profiling and measurements](Benchmarks/headless.md). The comparison measures ThrushCore against libghostty-vt and @xterm/headless on the same workloads, and with `--wasm` it times the package `Wasm/build.ts` writes against xterm under Node and Bun. It downloads and builds the pinned libghostty-vt with Zig on first use, checks that every core ends on the same screen, and writes `.build/benchmarks/comparison.json`. To see where ThrushCore spends its time on those workloads, run the Benchmark profile workflow, which samples it on a hosted Mac with `Benchmarks/comparison/profile.py`. See [the comparison report](Benchmarks/comparison.md).

Some apps build for Mac with only Command Line Tools, so Thrush must build without Xcode. CI checks this, and you can run the same build in a fresh shell with `DEVELOPER_DIR=/Library/Developer/CommandLineTools swift build -c release --target Thrush --scratch-path .build/command-line-tools`. The separate scratch path keeps it from rebuilding the Xcode toolchain's products.

Build the Release sample app with `scripts/build-app.sh sample mac` or `simulator`, and the end-to-end test app that mounts its window with `scripts/build-app.sh e2e mac` or `simulator`. See [running the sample app](README.md#try-the-sample-app) and [the end-to-end tests](docs/testing.md#end-to-end-tests).
