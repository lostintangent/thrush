# Thrush

Thrush is an embeddable terminal emulator for macOS, iOS and web apps. One emulator core, written in Swift, runs natively and as WebAssembly, with a Metal view for Mac and iPhone apps and a WebGL view for the browser. The code and the docs below are the source of truth. When work changes a decision a doc records, update that doc in the same change.

## Subsystems

Thrush is built from four things: the terminal, the view, the client and the server. The client speaks for the program and the view for the person. ThrushCore holds the terminal and the parts of the view and the client that read it, so every platform shares them. Each platform brings the rest.

- **The terminal** turns a program's output into a screen and answers its queries. Its parser splits bytes into text and control functions, and each one changes the terminal's state, its screen or both.
- **The view** shows the terminal to a person and takes what they do. Input turns keys, pastes and clicks into the bytes the program expects. The viewport is the screen as one person sees it: which rows show and where. So it's where frames come from and where a point becomes a cell, a link or a selection, and it keeps the person's scroll, selection and find, which the program never sees. Each platform brings its events, its renderer and VoiceOver.
- **The client** keeps the terminal in step with a program, through the app's own PTY or a WebSocket to a server. When it attaches to a server, a replay rebuilds the server's terminal on it. ThrushProtocol holds the decisions both ends make, and each platform brings its WebSocket.
- **The server** keeps each shell running between clients, and a client's `id` decides whether it starts a shell or goes back to one. A Mac app runs `TerminalServer` from Swift, and a JavaScript server runs it from WebAssembly.

The core knows nothing of sockets, native views or drawing. [The emulator design](docs/emulator.md) explains it.

- [`Sources/ThrushCore`](Sources/ThrushCore) holds the terminal (`Parser/`, `Terminal.swift`, `Functions/` and `Screen/`), `Input/`, `Replay.swift` and `Viewport/`.
- [`Sources/ThrushProtocol`](Sources/ThrushProtocol) holds both ends of [the protocol](docs/protocol.md), `ClientState` and `ServerState`, as state machines that touch no socket, timer or terminal.
- [`Sources/Thrush`](Sources/Thrush) is the library an app imports, with `Client/`, the Metal `Renderer/`, `View/`, and the `macOS/` and `iOS/` views. [Rendering](docs/rendering.md), [the client lifecycle](docs/design/lifecycle.md) and [Thrush on Mac and iPhone](docs/design/README.md) explain them.
- [`Sources/ThrushServer`](Sources/ThrushServer) is the library a Mac app links to keep its own shells. Its `TerminalServer` runs each shell in a pseudoterminal and serves it over the protocol.
- [`Sources/thrush-server`](Sources/thrush-server) runs a `TerminalServer` with any shell, for development and the live checks.
- [`Wasm`](Wasm) packages ThrushCore and ThrushProtocol as WebAssembly, with the browser's WebGL `TerminalView`, its `TerminalClient`, and a `TerminalServer` for JavaScript servers.
- [`examples/swiftui`](examples/swiftui) is the sample app.
- [`Tests`](Tests) and [`Benchmarks`](Benchmarks) hold the checks [Testing Thrush](docs/testing.md) describes.

## Principles

- The `ThrushCore` and `ThrushProtocol` targets use only the Swift standard library. No Foundation, Darwin or third-party code. The Wasm build keeps it that way, because Embedded Swift for WASI has no Foundation or Darwin.
- Add terminal behavior only when a named workflow or its recording needs it: the shell, Vim and Codex [workflows](docs/testing.md#live-workflows), or one in [Mutation's design](https://github.com/lostintangent/mutation/blob/main/docs/design.md).
- What an app needs lands as a library feature every app gets, and Thrush does no work for any one app. Adding a terminal stays as simple as adding a web terminal, or simpler: Thrush fits the grid, follows the theme, reconnects, holds typing and draws the phone's key row, so an app names its server and shell and presents one view.
- Every surface Thrush shows meets the standard of the best apps on its platform, Apple's own on Mac and iPhone and the best web apps in the browser, and matches [the design spec](docs/design/README.md). Beauty never costs latency or idle frames.
- Thrush fits apps that aren't built with Xcode. An app may link it statically, copy no SwiftPM resource bundles and build for Mac with Command Line Tools, which have no Metal compiler or SwiftUI macros. So the library products carry no resource bundles, the renderer compiles its shader from embedded source with `makeLibrary(source:)`, and code the Mac compiles uses no `@State` or `@Entry`. UI types are explicitly main-actor isolated, and no code blocks a cooperative thread, so apps can test with `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`, as CI does.
- Every new operation lands with its correctness checkpoint and its `ThrushBench` workload in the same change.
- ThrushCore is fast, correct and simple, and none of them is traded for another. The simplest, clearest design is the goal, and code that plain is also code people can learn from. Get speed from structure a reader would recognize, such as text runs, flat rows, a ring buffer and a parser that reads each sequence in the order it's written, never from awkward or surprising code. Keep the few low-level techniques in the files [the emulator design](docs/emulator.md) names, explained where they live.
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
- Benchmark reports stay out of the repository. Runs write them under `.build/benchmarks`, with the revision they measured. The [benchmark pages](Benchmarks/README.md) keep only today's summary numbers, and a change to the core refreshes the comparison's when it lands.
- Dogfood a change to what a view draws, how it lays out or how it takes input before you ask for review. Run it where people will: the sample app on the Mac, the iPhone Simulator in both orientations with the keyboard up and down, or Chrome and Safari for the browser view. Do what a person would with it, such as typing, scrolling, selecting, turning the phone or opening a link, in a shell, Vim or Codex. Attach screenshots or a short recording, and say what you tried and what you couldn't check. A fix also adds the core unit test that would have caught its bug, or a view test only when the bug broke a happy path.
- Commit messages use the imperative mood and end with the Copilot trailers.
- A release is a tag on a tree that passed [the release end-to-end run](docs/testing.md#before-a-release), with its release notes and `thrush-wasm.tgz` attached, and the user approves it after the [dogfooding](docs/testing.md#dogfooding) pass. Apps take Thrush only as tagged releases. [Mutation](https://github.com/lostintangent/mutation), Thrush's own terminal app, follows `main` on the public products alone, so it meets each change before a release does.
- Release notes list what people using a Thrush app will notice, with no opening sentence: the key new features under `## New Features`, then the fixes under `## Bug Fixes`, each in a line or two. Leave out installation, which the README covers, and testing, implementation details and anything not yet checked.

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
| The client, its WebSocket, `ThrushServer` or `thrush-server` | `scripts/test-integration.sh`, or name its `websocket` or `pty` part |
| The public API or the sample | `scripts/test-integration.sh sample` |
| The views, the renderer or input | `scripts/test-ios.sh`, then dogfood it as [shipping a change](#shipping-a-change) describes |
| The WebAssembly package | `scripts/test-wasm.sh` |
| The browser view, or the renderer it matches | `scripts/test-wasm.sh`, then `scripts/test-browsers.sh` |

`scripts/sync-conformance.sh --write` regenerates the conformance cases after the reference or a recording changes. See [the shell and Vim fixture reference](Tests/Fixtures/reference/shell-and-vim/README.md).

ThrushBench writes `.build/benchmarks/headless.json` and the comparison writes `.build/benchmarks/comparison.json`. [Headless measurements](Benchmarks/headless.md) and [the comparison report](Benchmarks/comparison.md) explain them and how to profile the core.

Some apps build for Mac with only Command Line Tools, so Thrush must build without Xcode. CI checks this, and you can run the same build in a fresh shell with `DEVELOPER_DIR=/Library/Developer/CommandLineTools swift build -c release --target Thrush --scratch-path .build/command-line-tools`. The separate scratch path keeps it from rebuilding the Xcode toolchain's products.

Build the Release sample app with `scripts/build-app.sh sample mac` or `simulator`, and the end-to-end test app that mounts its window with `scripts/build-app.sh e2e mac` or `simulator`. See [running the sample app](examples/swiftui/README.md) and [the end-to-end tests](docs/testing.md#end-to-end-tests).
