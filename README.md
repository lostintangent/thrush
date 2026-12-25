<p align="center"><img src="docs/Thrush-logo-amber.png" alt="The Thrush mark, an amber-chested bird with a terminal chevron in its blue-gray wing" width="240"></p>

# Thrush

Thrush is an embeddable terminal emulator for macOS, iOS and web apps. All you need to do is import a single view and connect it to a PTY, and you get a terminal that's fast, feature-rich and feels native to each platform.

Thrush is a single emulator core, written in Swift with zero dependencies, that runs natively and as WebAssembly. It has renderers for Metal on macOS and iOS and WebGL on the web, so the terminal looks and behaves exactly the same wherever you use it.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/thrush-dark.png">
  <img src="docs/images/thrush-light.png" alt="Thrush running GitHub Copilot in a Mac window, btop in Chrome, and Vim on an iPhone with the software keyboard and its Esc, Ctrl, Tab and arrow key row">
</picture>

> 🐦 **Want to try it out?** [Mutation](https://github.com/lostintangent/mutation) is a Mac workspace of tabs and splits for Thrush terminals and web pages. Thrush also powers the integrated terminal in [Toy Box](https://github.com/lostintangent/toy-box), in its web client and its native macOS and iOS apps.

## Features

- **One view for Mac, iPhone and the web:** `TerminalView` handles typing, selection, copy, find and links, and follows the system's light and dark appearance, in SwiftUI and in the browser. On Mac and iPhone, VoiceOver reads it too.
- **Made for phones:** A key row puts Esc, Ctrl, Tab and the arrows above the keyboard, and the terminal fits the rows above the keyboard, so Vim, Codex and other full-screen programs show their whole page while you type. The browser view floats the same row on a touch screen.
- **Scrolling that follows your finger:** Swipes, trackpads and mouse wheels move through history smoothly, and full-screen programs like Vim and less scroll too.
- **Clients that ride out the network:** A dropped connection reconnects on its own to the same shell, and a closed client keeps its last screen readable.
- **Correct:** Recorded Bash, Vim and Codex sessions, and a case for each control sequence it handles, must match an independent reference emulator on every push.
- **Fast:** The emulator outruns the other emulator cores it's [measured against](Benchmarks/comparison.md) on most workloads, and built for WebAssembly it beats xterm.js in the same JavaScript engine on every one. The view draws nothing while idle.
- **Any shell:** Connect a client over WebSocket, bring your own PTY in Swift for SSH or a local shell, or write any program's output to the browser view.
- **Shells that outlive the app:** A Mac app can keep its user's own shells in a process of its own, and a JavaScript server keeps each shell with a WebAssembly build of the same emulator. Either way, a client that attaches later sees the screen it missed.

## Add a terminal to a Mac or iPhone app

Thrush needs macOS 27 or iOS 27.2 and Swift 6.4, and a Mac app can build it with only Command Line Tools. Add the package and link the `Thrush` product to your app target.

```swift
.package(url: "https://github.com/lostintangent/thrush", from: "0.17.0")
```

Create a `TerminalClient` and show it in a `TerminalView`. Keep the client in a main-actor model that outlives the view, since it owns the terminal and its history.

```swift
import Thrush

// The same ID comes back to the same shell. Leave it out for a shell that ends when its socket closes.
let client = TerminalClient(url: URL(string: "https://example.com/terminal")!, id: shellID)

TerminalView(client)
```

The client opens `url` as you give it, with the shell's ID and grid added to its query, so your server takes the socket at whatever path and query you choose.

The view fits its grid to the space it's given, draws its own padding around it, and runs under bars and the home indicator on its own, with no `.padding()` or `.ignoresSafeArea()`. Links open through SwiftUI's `openURL`, so your app decides where they go. ⌘F finds in history, on the Mac in a bar over the terminal and on iPhone in the system's find navigator, which Find Selection in the edit menu opens too. Files dropped on the Mac view type their paths, quoted for the shell, and dropped text pastes. Each argument after the client is optional.

```swift
TerminalView(
    client,
    isActive: isSelectedTab,        // false while a tab stays in the hierarchy but is hidden
    theme: .dark,                   // nil follows the system appearance
    fontFamily: "Menlo",            // the system's monospaced font by default
    fontSize: 15,                   // nil is 13 pt, following Dynamic Type on iPhone
    cursorBlinks: false,            // keeps the cursor solid while it takes typing
    cursorShape: .bar,              // until the program asks for its own. A block by default
    confirmPaste: askBeforePasting, // nil pastes without asking
    showsKeyRow: false              // iPhone only. The row is shown by default
)
```

A program that hasn't turned bracketed paste on takes each line of a paste as if it were typed, Return and all, so a paste can run commands. The view calls `confirmPaste` with a paste or dropped text that would, one holding a line break while the program hasn't turned it on, and pastes it once your function returns `true`. Mutation asks in a sheet.

On the Mac, pass `optionAsMeta: .left`, `.right` or `.both` in place of `showsKeyRow` to make those Option keys Meta, so Option-B reaches the program as Escape and B. Without it, Option types é and ∂ as in any Mac app. Beside it, `menuItems` gives the terminal's right-click menu your own items, after a separator below Select All, and VoiceOver gets them as custom actions. The view asks for them each time, so their titles can follow your app's state.

Powerline's separators fill their cells in any font. A Nerd Font draws its own icons, and with any other font the view draws them from Symbols Nerd Font Mono when it can find it. To show them for everyone, bundle that font with your app and name it in your Info.plist, under `ATSApplicationFontsPath` on the Mac or `UIAppFonts` on iPhone, as [Mutation](https://github.com/lostintangent/mutation) does. Otherwise they show only where a person installed it.

For your own colors, edit a copy of `TerminalTheme.dark` or `.light` and pass it as `theme:`. Text under the cursor and in the selection takes black or white, whichever reads better, unless the theme sets `cursorForeground` or `selectionForeground`. So does text on the palette's colors, or in them, that would contrast by less than 4.5:1, such as bright white on blue in a powerline prompt. Find's matches draw on the palette's yellow unless it sets `match` or `currentMatch`. Below 1, `backgroundOpacity` lets what's behind the view show through the theme's background, such as a window's glass, while text and every other color stay opaque. A background the program sets stays opaque, and so does any under Reduce Transparency or Increase Contrast.

### Show the client's status

SwiftUI observes the client's state directly.

- `status` is `.connected`, `.disconnected`, `.full` while the server has every shell it allows open, or `.closed`, which keeps the last screen and history readable.
- `title` is the program's title, and `workingDirectory` the `file` URL the shell reports.
- `program` is what runs in the shell, such as `vim`, or `nil` at its prompt.
- `progress` is how far a long task such as a build says it has come, or `nil`.
- `size` is the terminal's grid, or `nil` until its first screen.
- `hasUnseenOutput` says the program wrote since the view last showed, so a tab can mark it.
- `localAddresses` lists the local addresses a program printed, such as a dev server's `http://localhost:5173/`, newest first.

fish 4 reports its working directory and its commands on its own, and zsh and bash do under [`TerminalServer`](#keep-shells-in-a-mac-app), which alone reports `program`.

Set `client.onBell` and `client.onNotification` to hear a program ring the bell or post a notification with OSC 9 or OSC 777, as agents and builds do when they finish. Set `client.onCommandStart` and `client.onCommandEnd`, which gets the exit status, to hear each command a shell marks with OSC 133. A command's start and end come before the title, working directory and progress the same output sets, so `title` is still the one a command ran under as it ends. A client hears only what happens while it's attached, and Thrush never plays a sound or shows a notification on its own.

`await client.commands(last: 3)` reads the shell's last 3 commands, oldest first, each with its `output`, its exit `status` and whether it `isRunning`, so an agent can hear `onCommandEnd` and then read what the command printed. It reads the history and screen the client keeps, even while Vim shows its own screen. A shell that marks no commands has none to read, and neither does a client before its first view attaches it.

`await client.screenText()` reads what the program shows now as text, so an agent sees Vim's screen or a command half typed at the prompt. It reads the alternate screen while a program shows it, or else the normal screen's rows, without history or where a person scrolled. Each row is a line ending in a line break, without its trailing spaces, and the blank rows after the last text are left out. A client before its first view attaches it reads `""`.

`client.isAtPrompt` says the shell waits at its prompt, so a command `send` types now starts and ends where the client hears it. zsh and bash 4.4 and later mark their commands under `TerminalServer` from the first prompt, and fish 4 does on its own once it has run a command. It's `false` while a command runs, in any other shell, such as the bash 3.2 macOS ships, and while the client isn't `.connected`.

The view uses the same marks. ⌘↑ and ⌘↓ jump between commands, and on the Mac a click on the bar beside a finished command, or Select Output in its right-click menu, selects its output.

A view attaches its client as it mounts, even while `isActive` is `false`, and a shell takes one client at a time, so mount views only for the shells your app owns, and release a client you won't show again. Passing a new `TerminalClient` to the same view starts over. [Client lifecycle](docs/design/lifecycle.md)

```swift
TerminalView(client)
    .toolbar {
        if client.status == .closed {
            Button("New Shell", action: newShell)
        }
    }
```

### Connect over WebSocket

The client opens a WebSocket at `url` each time it attaches, and your server speaks the [Thrush terminal protocol](docs/protocol.md). Give each shell a stable ID, such as a UUID the app saves, so a reconnect or a relaunch comes back to the same shell. Pass your own `urlSession:` for the server's cookies, headers, proxy or certificate trust. The client keeps as many rows of history as the server says it keeps, or 1,000 when it doesn't say. Pass `command:` to run a command in the shell the client starts. The client types it at the shell's first prompt, followed by Return, so it lands in the shell's history and the shell stays when it ends, and it never types it into a shell it resumes. `TerminalClient(command:pty:)` types it the same way. To type into the shell later, call `await client.send("make\r")`. It types as keys do, never as a bracketed paste, and waits while the client reconnects or no view shows it. [The sample's window](examples/swiftui/Sources/Sample/ShellWindow.swift)

### Bring your own PTY

For SSH or a local shell, give the client a `pty` that opens one and returns a `PTY`. In this example, the app provides the SSH client and its sendable `ShellChannel`.

```swift
import Foundation
import Thrush

struct SSHShell: PTY {
    let channel: ShellChannel

    func read() async throws -> Data? { try await channel.readOutput() }
    func write(_ bytes: Data) async throws { try await channel.sendInput(bytes) }
    func resize(to size: Terminal.Size) async throws {
        try await channel.setWindowSize(columns: size.columns, rows: size.rows)
    }
    func close() async { await channel.shutdown() }
}

let client = TerminalClient(pty: { size in
    let channel = try await ssh.openShell(columns: size.columns, rows: size.rows)
    return SSHShell(channel: channel)
})

TerminalView(client)
```

Return `nil` from `read()` after the last output, and make `close()` release the PTY and wake pending reads. During a drag the client resizes the PTY to the first grid at once, then to the newest once the program has drawn for the last, as a server's shell does. When the PTY ends, the client closes with its last screen intact. The client keeps 1,000 rows of history, and `TerminalClient(historyLimit:pty:)` keeps up to 10,000.

## Add a terminal to a web app

The same terminal runs in a web page, drawn with WebGL2, and needs Safari 26.2 or Chrome 143 or later. It takes last year's browsers and uses any web API they share, with no fallback for an older one, so the floor moves up a year when each new Safari ships. Each release attaches it as `thrush-wasm.tgz`, a package named `thrush` with types and no dependencies. Install it from a release's own URL, since your lockfile records the tarball's hash.

```sh
bun add https://github.com/lostintangent/thrush/releases/download/v0.17.0/thrush-wasm.tgz
```

Create a `TerminalClient` and show it in a `TerminalView`. The view fills the element you give it, padding included, and lays its grid inside the element's padding, which shows the terminal's background. An element with no padding gets the Mac's, 12 px at the sides and 10 px at the top and bottom.

```ts
import { TerminalClient, TerminalView } from "thrush";

// The same ID comes back to the same shell, after a reload too. Leave it out for a shell that ends when its socket closes.
const client = new TerminalClient({ url: "/terminal", id: shellID });

const view = new TerminalView({ element: document.getElementById("terminal")!, client });
```

The client works as a native one does. It opens `url`, which may be relative to the page, with the shell's ID and grid added to its query, so your server takes the socket at whatever path you choose. It reconnects and resumes on its own, keeps as many rows of history as the server says it keeps, and holds what a person types until the shell can take it. Pass `command`, such as `command: "npm test"`, to run it in the shell the client starts, typed at its first prompt and never again in a shell the client comes back to. Call `client.send("make\r")` to type into the shell later. It types as keys do, never as a bracketed paste, and waits while the client reconnects or no view shows it. A React app makes the view with a ref and needs no component.

Each option after the client is optional.

```ts
const view = new TerminalView({
    element,
    client,
    autoFocus: true,                // takes the keyboard as the view is made
    theme: TerminalTheme.dark,      // without one, the view follows the system appearance
    fontFamily: "Menlo",            // the system's monospaced font by default
    fontSize: 15,                   // 13 px by default
    lineHeight: 1,                  // rows as tight as the font allows. 18/14 of the size by default
    cursorBlinks: false,            // keeps the cursor solid while it takes typing
    cursorShape: "bar",             // until the program asks for its own. A block by default
    showsKeyRow: false,             // touch screens only. The row is shown by default
});
```

For your own colors, edit a copy of `TerminalTheme.dark` or `.light`, such as `{ ...TerminalTheme.dark, background: "#1e1e1e" }`. The view draws outside the page's styles, so give it resolved colors, as `getComputedStyle` returns them, rather than a `var()`. Below 1, `backgroundOpacity` lets the page show through the theme's background while text and every other color stay opaque, as on the Mac. A background the program sets stays opaque, and so does any while the system asks for reduced transparency or more contrast.

The view takes a new `theme`, `fontFamily`, `fontSize`, `lineHeight` or `cursorShape` while it shows, such as `view.fontSize += 1` for ⌘+. A new font fits the grid again, as a resize does.

A shell that marks its commands with OSC 133 lets a person on Apple's systems jump between them with ⌘↑ and ⌘↓, and the bar beside the command a jump lands on shows in the page's `accent-color` for a second, or the theme's blue without one. In a desktop browser with a mouse, the bar shows faintly beside a finished command under the pointer, and a click on it selects the command's output. On Apple's systems, ⌘← and ⌘→ move to the start and end of the line as in any Mac text field, as Control-A and Control-E to a shell and as Home and End to a full-screen program, and with ⇧ a full-screen program hears Shift-Home and Shift-End to select to them.

A ⌘-click on a link opens it in a new tab, as a Control-click does off Apple's systems and a tap does on a touch screen. An app that opens links itself passes `onLink`, such as `onLink: (url, event) => openPane(url, event.shiftKey)`, which gets each link and its click in the new tab's place.

On Apple's systems ⌘C and ⌘V copy and paste. Elsewhere Control-Shift-C and Control-Shift-V do, so Control-C and Control-V reach the program. A program's copy, such as a yank in Neovim, goes to the clipboard too. Where the browser refuses it, it waits for the next key or click in the page.

An app takes a key for itself, such as ⌘↑ for its own command, by calling `preventDefault()` on its keydown before the view hears it, from a listener on the window in the capture phase. The view then leaves that key, as a Mac view leaves a key a menu item claims.

An app reads what's selected with `view.selection`, as a copy would, or `""`.

Find runs from the app's own bar. As a person types a query or presses Return, the bar calls `view.findNext(query)`, with `view.findPrevious(query)` for Shift-Return and `view.endFind()` as the bar closes, which selects the current match. Every match is highlighted, and next goes older, up the screen. Case doesn't count unless the app passes `{ matchCase: true }`. `onMatches` receives the count and the current match's number from the newest, so the bar can read "3 of 12" while the program writes.

An app that draws keys of its own on a touch screen passes `showsKeyRow: false`, and each of its keys calls `sendKey`, such as `view.sendKey({ key: "c", ctrlKey: true })`. The program gets what that key would type under the modes it set.

### Show the client's status

```ts
const client = new TerminalClient({
    url: "/terminal",
    id: shellID,
    onStatus: (status) => render(status), // "connected", "disconnected", "full" or "closed"
    onTitle: (title) => (tab.title = title),
});

// To end the shell for good, as a Close button does, close the client, and its status turns "closed".
closeButton.onclick = () => client.close();

// Disposing the view is all the cleanup it needs. Its client lets go of the socket and its terminal, and the server
// keeps a shell with an ID for a while, so a new view of the client, or of a new one with the same ID, comes back to it.
view.dispose();
```

A client shows in one view at a time, so keep one view per client and move it to another element with `view.mount(element)`.

The client also tells the app what the program reports about itself as it changes: `onTitle`, `onWorkingDirectory` with a `file` URL, `onProgress` with `{ state, percent }` or `undefined` once it ends, `onBell`, `onNotification` with `{ title, body }`, `onCommandStart`, and `onCommandEnd` with the exit status. A command's start and end come before the title, working directory and progress the same output sets. Thrush never sounds or flashes on its own.

`client.commands(3)` reads the shell's last 3 commands as the Swift client does, each with its `output`, its `status` or `undefined`, and whether it `isRunning`. A client over a socket frees its terminal once its view is disposed, so it reads none until a new view shows it. `client.screenText()` reads the program's screen as the Swift client's does, and `""` while the client has no terminal, as before its first view. `client.isAtPrompt` says the shell waits at its prompt as the Swift client's does, and it's `false` while the client isn't `"connected"`.

### Connect any other program

For a program your app reaches its own way, such as Electron's IPC to node-pty, give the client a `pty` that opens one and returns a `PTY`.

```ts
import { TerminalClient, TerminalView } from "thrush";

const client = new TerminalClient({
    // Opens the program at the grid that fits the first view that shows the client.
    pty: async (terminal) => {
        const pty = await openPTY(terminal.columns, terminal.rows);
        pty.onOutput = (bytes) => terminal.write(bytes);
        pty.onExit = () => terminal.close();
        return {
            write: (bytes) => pty.write(bytes), // what a person types and pastes, and the terminal's replies
            resize: (columns, rows) => {
                pty.resize(columns, rows); // the grid that fits the view
                terminal.resize(columns, rows); // the grid the program took
            },
            close: () => pty.kill(), // when the app closes the client
        };
    },
});

const view = new TerminalView({ element: document.getElementById("terminal")!, client });
```

The client asks the PTY for the grid that fits the view, and the terminal takes a grid only when the program reports it with `terminal.resize`, in order with its output, so the screen changes grid where the program's output does. A plain PTY reports each grid once it resizes, as above. A program that comes back with a screen, such as a shell your app restores, reports the grid it had before the output it printed there. The client asks for a drag's first grid at once, then for the newest once the program has drawn for the last, as a server's shell does. A `pty` or `resize` that throws ends the program. The client keeps 1,000 rows of history, and `historyLimit` keeps up to 10,000. It keeps reading while no view shows it, so a new view shows its screen at once. It opens its PTY once, on a blank terminal, so a replay of the program's screen is just its first output, and a new client starts over.

### Bundle and serve the package

The view's module fetches `thrush.wasm` from beside it, so serve the package's files together, and serve `.wasm` files as `application/wasm`, which browsers need to compile them as they download.

Vite 8 bundles the package as it is. Vite 7 and earlier need it kept out of their dev server's prebundling, which moves the module away from its WebAssembly, and Vite 6 and earlier need a build target with top-level `await`.

```ts
import { defineConfig } from "vite";

export default defineConfig({
    optimizeDeps: { exclude: ["thrush"] }, // Vite 7 and earlier
    build: { target: "es2022" }, // Vite 6 and earlier
});
```

A page's Content Security Policy needs `'wasm-unsafe-eval'` in `script-src`, and the client's server in `connect-src`, which `'self'` covers on the page's own host.

## Keep shells in a Mac app

A Mac app can run its own shells with `TerminalServer`, so they outlive its windows and the app itself. Link the `ThrushServer` product to the app's target. The server serves the shells to the app's `TerminalClient`s over [the terminal protocol](docs/protocol.md) on 127.0.0.1, at the address it keeps in a file the app names.

- Each shell is the user's login shell, or the shell a client's URL names as `shell` when that's the path of a program. It starts in their home folder, or in the folder a client's URL names as `directory`, at that path even when it runs through a link.
- A shell starts with what a login gives every app, such as `HOME`, `TMPDIR`, `LANG` and `SSH_AUTH_SOCK`, and its login builds the rest, so it's the same whoever started the server.
- Pass `environment:` to give each new shell the app's own variables over those, by the ID its client asked for, such as that ID for a tool the app puts on its `PATH`. A `PATH` replaces the login's /usr/bin:/bin:/usr/sbin:/sbin, and the login shell puts the folders /etc/paths names ahead of it, so a folder the app adds comes after the system's.
- zsh, bash and fish report the folder they're in as the client's `workingDirectory`, and mark each command's prompt, start and end with OSC 133, so the client hears each command start and end. fish does both on its own, and zsh and bash run [Thrush's script for each](Sources/ThrushServer/Shells), which adds hooks to their startup files without changing them. bash runs its script as `PROMPT_COMMAND`, so a bash whose own startup files replace `PROMPT_COMMAND` rather than add to it doesn't, and bash 3.2, which macOS ships, marks only its prompts. zsh also marks where its prompt ends, and fish asks to hear clicks on its command line, so a click or tap in the line being typed moves the shell's cursor there, in `TerminalView` and the browser's view alike.
- The server reports the program in each shell's foreground as the client's `program`, by the name it ran under, such as `vim`. A script that runs through its `#!` line reports its own name rather than its interpreter's, so `copilot` reports `copilot`, not `node`.
- The server opens only a socket whose URL carries its `secret`, so other users and web pages can't reach the shells.
- The file holds the server's port and secret, and only the user can read it. `url(file:)` picks them the first time, so the app knows where its shells are before the server starts, and a server that starts again listens where its clients left it. When something else took the port meanwhile, the server listens at another and writes that to the file.
- `process(file:)` names the server's process while it runs, and nil once it ends, however it ends. A second server on the same file returns at once, so the app can start one whenever it finds none.
- A shell lives until it ends. A client that comes back resumes it, and one that falls behind catches up with a replay.
- Once the app updates, `update(file:)` moves the server onto the new build. The server runs the app's executable, now the new build, in its own place as the same process, with every shell, its port and its file, and each client resumes its shell with the screen it had. A server whose app moved serves its shells from the build it runs until it ends, and the next server starts from wherever the app is.
- Each shell keeps 1,000 rows of history, or up to 10,000 with the `historyLimit` you pass, and its clients keep as many.
- Past 16 shells, or the `limit` you pass, a new one ends the detached shell idle longest at its prompt. When every shell has a client or a running program, the server turns a new client away.

The server starts each shell by launching the app's own executable again, so ask it first thing in `main` whether this process is one of those. Then run the server in a process of its own, such as a launch agent, so its shells outlive the app. Before the app shows a terminal, move a running server onto its build, or start one when none runs.

```swift
import Foundation
import ThrushServer

@main
enum Main {
    @MainActor static func main() throws {
        TerminalServer.runShellIfLaunched()
        let file = URL.applicationSupportDirectory.appending(path: "MyApp/Server.json")
        // Run until SIGTERM.
        if CommandLine.arguments.contains("--server") { return try TerminalServer(file: file, limit: 64).run() }
        TerminalServer.update(file: file)
        if TerminalServer.process(file: file) == nil {
            // Launch this executable with --server in a process of its own.
        }
        MyApp.main()
    }
}
```

Each client then asks for its shell at the file's URL, with the folder a new shell starts in. Add `shell` to name the shell a new one starts.

```swift
var url = URLComponents(url: TerminalServer.url(file: file), resolvingAgainstBaseURL: false)!
url.queryItems?.append(.init(name: "directory", value: folder.path))
let client = TerminalClient(url: url.url!, id: shellID)
```

## Keep terminals on a JavaScript server

The package's `thrush/core` runs the same emulator on Bun and Node 22.3 and later. A `TerminalServer` keeps a terminal for each shell and serves `TerminalClient`s, native or in a browser, over [the terminal protocol](docs/protocol.md), with the same rules as [a Mac app's server](#keep-shells-in-a-mac-app), except that a shell no client shows can time out. You supply how a shell starts and who may reach it, and the server does the rest.

- A client that drops resumes, and one that attaches later sees the screen it missed.
- A shell goes to the client that asked for it last.
- A shell no client shows ends once it's written nothing for 5 minutes. A shell with a client never times out.
- Past 16 shells, a new one ends the detached shell idle longest. When every shell has a client, the server turns a new client away, and its client reports `full` while it keeps trying.
- A client that falls behind skips the shell's output and catches up with a replay.
- Each shell is the server's `shell`, `$SHELL` by default, and zsh, bash and fish report the folder they're in and mark their commands, as on a Mac.

```ts
import { TerminalServer } from "thrush/core";

// The server makes a terminal for each shell, which names the shell and what Thrush adds to its environment. Start the
// shell in a PTY for it, here Bun's, and write what the PTY reads to the terminal. node-pty works too, with
// `encoding: null` for bytes and its `kill` as `close`.
const server = new TerminalServer((terminal) => {
    const program = Bun.spawn([terminal.shell, "-l"], {
        env: { ...process.env, ...terminal.environment },
        terminal: { cols: terminal.columns, rows: terminal.rows, data: (_, bytes) => terminal.write(bytes) },
    });
    program.exited.then(() => terminal.close());
    // The server writes what clients type to the PTY, resizes it and closes it, which hangs up the shell.
    return program.terminal!;
});

Bun.serve({
    routes: {
        // Clients open the URL your app gives them, here /terminal. Check who may reach the shell before you upgrade.
        "/terminal": (request, bun) =>
            bun.upgrade(request, { data: { url: request.url } }) ? undefined : new Response(null, { status: 400 }),
    },
    websocket: {
        data: {} as { url: string; attachment?: ReturnType<TerminalServer["attach"]> },
        open(socket) {
            socket.data.attachment = server.attach(socket, socket.data.url);
        },
        message: (socket, data) => socket.data.attachment?.message(data),
        close: (socket) => socket.data.attachment?.close(),
    },
});

// When the server stops, end every shell and close every socket.
process.on("SIGTERM", () => server.dispose().then(() => process.exit()));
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

To change the defaults, pass `{ pty, idleTimeout, limit, shell }` instead, with `idleTimeout` in minutes. Set the server's `shell` to change the shell each new terminal starts, and those already running keep theirs.

### Use a protocol of your own

Keep a `Terminal` for each shell. It keeps 1,000 rows of history, and `new Terminal(80, 24, historyLimit)` keeps up to 10,000. Its replay redraws the screen on any VT client, such as Thrush or xterm.js.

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
