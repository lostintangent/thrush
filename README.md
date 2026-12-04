<p align="center"><img src="docs/Thrush-logo-amber.png" alt="The Thrush mark, an amber-chested bird with a terminal chevron in its blue-gray wing" width="240"></p>

# Thrush

Thrush is a native terminal for Mac and iPhone apps. Add one SwiftUI view, connect it to a shell, and your app gets a terminal that's fast, correct and at home on both platforms, from a quick `ls` to a full Vim or Codex session.

It's written in Swift with no dependencies: its own emulator, a Metal renderer and native text input. [Toy Box](https://github.com/lostintangent/toy-box) is the first app to use it.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/thrush-dark.png">
  <img src="docs/images/thrush-light.png" alt="Thrush running Codex in a Mac window and Vim on an iPhone with the software keyboard and its Esc, Ctrl, Tab and arrow key row">
</picture>

## Features

- **One view for Mac and iPhone:** `TerminalView` handles typing, selection, copy, links and VoiceOver, and follows the system's light and dark appearance.
- **Made for iPhone:** A key row puts Esc, Ctrl, Tab and the arrows above the keyboard, and the terminal fits the rows above the keyboard, so Vim, Codex and other full-screen programs show their whole page while you type.
- **Scrolling that follows your finger:** Swipes, trackpads and mouse wheels move through history smoothly, and full-screen programs like Vim and less scroll too.
- **Sessions that ride out the network:** A dropped connection reconnects on its own to the same shell, and a closed session keeps its last screen readable.
- **Correct:** Recorded Bash, Vim and Codex sessions, and a case for each control sequence it handles, must match an independent reference emulator on every push.
- **Fast:** The emulator outruns the other emulator cores it's [measured against](Benchmarks/comparison.md) on most workloads, and the view draws nothing while idle.
- **Any shell:** Connect with the built-in WebSocket transport, or bring your own for SSH or a local PTY.
- **The same emulator on your server:** A JavaScript server keeps each shell for Thrush's sessions with a WebAssembly build of the same emulator, so a client that attaches later sees the screen it missed.

## Add a terminal to an app

Thrush needs macOS 27 or iOS 27.2 and Swift 6.4, and a Mac app can build it with only Command Line Tools. Add the package and link the `Thrush` product to your app target.

```swift
.package(url: "https://github.com/lostintangent/thrush", from: "0.9.0")
```

Create a `TerminalSession` and show it in a `TerminalView`. Keep the session in a main-actor model that outlives the view, since it owns the terminal and its history.

```swift
import Thrush

// The same ID comes back to the same shell. Leave it out for a shell that ends when its socket closes.
let session = TerminalSession(url: URL(string: "https://example.com/terminal")!, id: shellID)

TerminalView(session)
```

The session opens `url` as you give it, with the shell's ID and grid added to its query, so your server takes the socket at whatever path and query you choose.

The view fits its grid to the space it's given, draws its own padding around it, and runs under bars and the home indicator on its own, with no `.padding()` or `.ignoresSafeArea()`. Links open through SwiftUI's `openURL`, so your app decides where they go. Each argument after the session is optional.

```swift
TerminalView(
    session,
    isActive: isSelectedTab,        // false while a tab stays in the hierarchy but is hidden
    theme: .dark,                   // nil follows the system appearance
    fontSize: 15,                   // nil is 13 pt, following Dynamic Type on iPhone
    blinksCursor: false,            // keeps the cursor solid while it takes typing
    showsKeyRow: false              // iPhone only. The row is shown by default
)
```

For your own colors, edit a copy of `TerminalTheme.dark` or `.light` and pass it as `theme:`. Text under the cursor and in the selection takes black or white, whichever reads better, unless the theme sets `cursorForeground` or `selectionForeground`.

### Show the session's status

SwiftUI observes `session.title` and `session.status` directly. The status is `.connected`, `.disconnected`, `.full` or `.closed`. A session is `.full` while the server has every shell it allows open. It keeps trying and connects once one lets go. A closed session keeps its last screen and history readable, and passing a new `TerminalSession` to the same view starts over. [Session lifecycle](docs/design/lifecycle.md)

```swift
TerminalView(session)
    .toolbar {
        if session.status == .closed {
            Button("New Shell", action: newShell)
        }
    }
```

### Connect over WebSocket

The session opens a WebSocket at `url` each time it attaches, and your server speaks the [Thrush terminal protocol](docs/protocol.md). Give each shell a stable ID, such as a UUID the app saves, so a reconnect or a relaunch comes back to the same shell. Pass your own `urlSession:` for the server's cookies, headers, proxy or certificate trust. [The sample's window](examples/swiftui/Sources/Sample/ShellWindow.swift)

### Bring your own transport

For SSH or a local PTY, supply a `TerminalTransport`. In this example, the app provides the SSH client and its sendable `ShellChannel`.

```swift
import Foundation
import Thrush

struct SSHTransport: TerminalTransport {
    let channel: ShellChannel

    func read() async throws -> Data? { try await channel.readOutput() }
    func write(_ bytes: Data) async throws { try await channel.sendInput(bytes) }
    func resize(to size: Terminal.Size) async throws {
        try await channel.setWindowSize(columns: size.columns, rows: size.rows)
    }
    func close() async { await channel.shutdown() }
}

let session = TerminalSession(openTransport: { size in
    let channel = try await ssh.openShell(columns: size.columns, rows: size.rows)
    return SSHTransport(channel: channel)
})

TerminalView(session)
```

Return `nil` from `read()` after the last output, and make `close()` release the transport and wake pending reads. When the transport ends, the session closes with its last screen intact.

## Keep terminals on a JavaScript server

A server keeps a terminal for each shell, so a client that attaches later sees the screen it missed. For Bun and Node 22 and later, each release attaches Thrush's emulator as `thrush-wasm.tgz`, a package named `thrush` with types and no dependencies, and `thrush/core` holds what a server keeps. Install it from a release's own URL, since your lockfile records the tarball's hash. Its modules use WebAssembly SIMD, so a browser that loads one needs Safari 16.4 or Chrome 91 or later.

```sh
bun add https://github.com/lostintangent/thrush/releases/download/v0.9.0/thrush-wasm.tgz
```

A `TerminalHost` serves `TerminalSession`s, native or in a browser, over [the terminal protocol](docs/protocol.md), with the same rules as the `ThrushServer` the sample connects to. It starts each shell with your `spawn`, resumes a client that drops, gives a shell to the client that asked for it last, and ends a shell no client shows once it's written nothing for the idle timeout, 5 minutes by default. A shell with a client never times out. Past its limit of 16 shells, a new one ends the detached shell idle longest. When every shell has a client, the host turns the new client away, and its session reports `full` while it keeps trying. While a client falls behind, it skips the shell's output and catches up with a replay.

```ts
import { TerminalHost } from "thrush/core";

// The host makes a terminal for each shell. Start the shell's program in a PTY for it, here Bun's, and write what
// the PTY reads to the terminal. node-pty works too, with `encoding: null` for its output's bytes.
const host = new TerminalHost((terminal) => {
    const pty = Bun.spawn([process.env.SHELL ?? "/bin/bash", "-l"], {
        env: { ...process.env, TERM: "xterm-256color" },
        terminal: { cols: terminal.columns, rows: terminal.rows, data: (_, bytes) => terminal.write(bytes) },
    });
    pty.exited.then(() => terminal.close());
    // The host writes what clients type to the PTY, resizes it and closes it.
    return {
        write: (bytes) => pty.terminal!.write(bytes),
        resize: ({ columns, rows }) => pty.terminal!.resize(columns, rows),
        // A hang-up, since an interactive shell ignores SIGTERM.
        close: () => {
            pty.kill("SIGHUP");
            return pty.exited;
        },
    };
});

Bun.serve({
    routes: {
        // Sessions open the URL your app gives them, here /terminal. Check who may reach the shell before you upgrade.
        "/terminal": (request, server) =>
            server.upgrade(request, { data: { url: request.url } }) ? undefined : new Response(null, { status: 400 }),
    },
    websocket: {
        data: {} as { url: string; attachment?: ReturnType<TerminalHost["attach"]> },
        open(socket) {
            socket.data.attachment = host.attach(socket, socket.data.url);
        },
        message: (socket, data) => socket.data.attachment?.message(data),
        close: (socket) => socket.data.attachment?.close(),
    },
});

// When the server stops, end every shell and close every socket.
process.on("SIGTERM", () => host.dispose().then(() => process.exit()));
```

`attach` takes a socket from Bun, `ws` or crossws and the URL of the request that opened it. Its attachment takes each message the socket receives as the library hands it over, and tells the protocol's controls from keys itself.

```ts
// Bun
message: (socket, data) => socket.data.attachment?.message(data),
// ws, whose second argument says whether the message was binary
socket.on("message", attachment.message);
// crossws, whose peer is the socket
message: (peer, message) => attachment.message(message.rawData),
```

To change the defaults, pass `{ spawn, idleTimeout, limit }` instead, with `idleTimeout` in minutes.

For a protocol of your own, keep a `Terminal` for each shell. Its replay redraws the screen on any VT client, such as Thrush or xterm.js.

```ts
import { Terminal } from "thrush/core";

const terminal = new Terminal(80, 24);

// Write each chunk of the shell's output to the terminal. An attached client also receives it and
// answers its queries, such as a cursor position request, so send the terminal's reply to the shell
// only when no client is attached.
const reply = terminal.write(output);
if (client) client.send(output);
else if (reply) pty.write(reply);

// Resize the terminal with the shell's PTY, then answer the client. It keeps the old grid until the
// answer, so both terminals take the new one between the same bytes of output.
terminal.resize(120, 40);
client.send(JSON.stringify({ type: "resize", cols: 120, rows: 40 }));

// A client that attaches at the terminal's size gets the replay, and then live output.
client.send(terminal.replay());

// Free the terminal when its shell ends.
terminal.dispose();
```

## Show a terminal in a web page

The same package draws a terminal in a browser with WebGL2. A `TerminalView` from `thrush` fills the element it's given and draws its own padding, so give the element none. Its module fetches `thrush.wasm` and `session.wasm` from beside it, so serve the package's files together. Without a theme, it follows the system's light and dark appearance. For your own colors, edit a copy of `TerminalTheme.dark` or `.light`, such as `{ ...TerminalTheme.dark, background: "#1e1e1e", cursor: "#0a84ff" }`, and pass it as `theme`. As in Swift, text under the cursor and in the selection takes black or white unless the theme sets `cursorForeground` or `selectionForeground`. The view draws outside the page's styles, so give it resolved colors, as `getComputedStyle` returns them, rather than a `var()`. It draws with the system's monospaced font unless you pass `fontFamily`, since Thrush ships no font. On Apple's systems ⌘C and ⌘V copy and paste. Elsewhere Control-Shift-C and Control-Shift-V do, as in other terminals there, so Control-C and Control-V reach the program. On a touch screen, it floats iPhone's key row of Esc, Ctrl, Tab and the arrows above the keyboard, and fits the grid above it.

For a shell on a server that speaks [the terminal protocol](docs/protocol.md), give the view a `TerminalSession`. Like a native session, it opens the shell at the grid that fits the view, reconnects and resumes, holds what a person types until the shell can take it, and gives the shell up to another client until a key takes it back.

```ts
import { TerminalSession, TerminalView } from "thrush";

// The URL may be relative to the page. The same ID comes back to the same shell, after a reload too. Leave it out
// for a shell that ends when its socket closes.
const session = new TerminalSession({
    url: "/terminal",
    id: "shell-1",
    onStatus: (status) => render(status), // "connected", "disconnected", "full" or "closed"
});
// autoFocus takes the keyboard as the view is made, as a page's autofocus does.
const view = new TerminalView({ element: document.getElementById("terminal")!, session, autoFocus: true });

// A session shows in one view at a time, so keep one view per session and move it with mount. To end the shell for
// good, as a Close button does, close the view's session, and its status turns "closed".
closeButton.onclick = () => view.session?.close();

// Disposing the view is all the cleanup it needs. A shell with an ID waits for a while, so a new view with the same
// ID comes back to it, and a shell without one ends.
view.dispose();
```

For any other program, write its output to the view and send the program the view's input.

```ts
import { TerminalView } from "thrush";

const view = new TerminalView({
    element: document.getElementById("terminal")!,
    // Send what a person types and pastes, and the terminal's replies to the shell's queries, to the shell.
    onInput: (bytes) => shell.write(bytes),
    // Ask the shell's server to resize its PTY to the grid that fits the view. The first call comes once the
    // element is laid out, so start the shell then to open it at that size. Without onFit, the view resizes itself.
    onFit: (columns, rows) => shell.resize(columns, rows),
});
shell.onOutput = (bytes) => view.write(bytes);
// Resize the view when the server answers, in order with the output the shell draws for the new grid.
shell.onResize = (columns, rows) => view.resize(columns, rows);

// A replay redraws a terminal on a blank one, so reset the view and write the whole replay at once. The view keeps
// its theme, its focus and the reader's place in history.
view.reset();
view.write(replay);

// Move the view to another element without losing its terminal, and free it when you're done.
view.mount(document.getElementById("sidebar")!);
view.dispose();
```

On a touch screen, an app that draws keys of its own passes `showsKeyRow: false` to leave out the view's row, and the grid then fits above the keyboard alone. Each of its keys calls `sendKey` with a keyboard event's names, such as `view.sendKey({ key: "Escape" })` or `view.sendKey({ key: "c", ctrlKey: true })`. The program gets what that key typed would send, under the modes it set, so an arrow follows Vim's application cursor keys. The keyboard and focus stay where they are, and the view returns to the latest.

### Bundle and serve the package

Vite 8 bundles the package as it is. Vite 7 and earlier need it kept out of their dev server's prebundling, which moves the module away from its WebAssembly, and Vite 6 and earlier need a build target with top-level `await`. Serve `.wasm` files as `application/wasm`, which browsers need to compile them as they download.

A page's Content Security Policy needs `'wasm-unsafe-eval'` in `script-src`, and the session's server in `connect-src`, which `'self'` covers on the page's own host. A Vite build inlines `session.wasm` as a `data:` URL, so allow `data:` in `connect-src` too, or keep it a file.

```ts
import { defineConfig } from "vite";

export default defineConfig({
    optimizeDeps: { exclude: ["thrush"] }, // Vite 7 and earlier
    build: {
        target: "es2022", // Vite 6 and earlier
        // Keep session.wasm a file, rather than a data: URL.
        assetsInlineLimit: (file) => (file.endsWith(".wasm") ? false : undefined),
    },
});
```

## Try the sample app

The sample in `examples/swiftui` is one SwiftUI app for Mac and iPhone that depends only on `Thrush`. From the repository root, start the local server, which opens a real shell when the app connects.

```sh
swift run ThrushServer
```

In a second terminal, build and open the Mac app.

```sh
scripts/build-app.sh sample mac && open .build/sample/mac/Thrush.app
```

Or run it in the iPhone Simulator.

```sh
scripts/build-app.sh sample simulator
xcrun simctl install booted .build/sample/simulator/Thrush.app
xcrun simctl launch booted app.thrush.sample
```

Launch either app with `-server http://host:port` to use another server. Each window keeps its shell's ID when the system restores it, so it reattaches to the shell if the app is back within the 5 minutes the bundled server keeps a dropped shell. Windows come back after Quit and Keep Windows (⌥⌘Q) on Mac and after iOS ends the app in the background. A plain Quit, or swiping the app away on iPhone, opens a new shell.

## Benchmarks

`swift run -c release ThrushBench` checks every recording against the reference emulator, then measures it. These numbers come from one M1 Max.

| Measure | Result |
| --- | --- |
| Sustained output | 1,596 MiB/s at 80 × 24 |
| Resize with full history | Under 0.7 ms at p95, well inside one 120 Hz frame |
| Idle | Zero frames |

[Benchmarks](Benchmarks/README.md) covers each measurement and how to run it.

## Develop

[AGENTS.md](AGENTS.md) lists the build and test commands, [Testing Thrush](docs/testing.md) covers every test layer, and [the plan](docs/plan.md) is the source of truth for requirements, contracts and budgets.

## License

Thrush is available under the [MIT License](LICENSE).
