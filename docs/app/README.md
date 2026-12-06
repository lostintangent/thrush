# Thrush for Mac

Thrush for Mac is the terminal we build on Thrush and use every day. It aims to be the most beautiful, modern and powerful terminal on the Mac, and to show what Thrush makes possible. It's one app you download from this repository's releases, with the server that runs your shells bundled inside it.

It's also Thrush's most demanding consumer. Living in it every day finds what no test does, and each thing that gets in the way becomes a workflow the library serves. [The design](design.md) shows how it looks.

## What makes it Thrush's

Every Mac terminal runs a shell in a window. Thrush for Mac is built around what only Thrush does.

- **Your shells outlive the app.** The bundled server keeps every shell running when you quit, when the app crashes and when it updates. Open the app again and every window, tab and split comes back with its shell still running, its history included, through [replay](../emulator.md). You get what tmux gives you without learning tmux.
- **A workspace, not just a terminal.** A tab is a terminal or a web page. Run a dev server in one tab and its page opens in the next, or beside it in a split. A link a program prints opens in a tab of the same window, and the address a dev server prints becomes a button that opens it.
- **Fast everywhere it counts.** Thrush's core outruns the cores other terminals use. The app launches straight into live shells, scrolls at the display's rate and sits at zero frames when nothing changes.
- **Motion that means something.** Copied text glows, a find match pops and deleted text fades, so you see what happened without looking for it. Tabs move like things you can hold.
- **Your shells anywhere, later.** The same server can show your Mac's shells in any browser, through Thrush's browser view, and on your iPhone. That comes after the Mac app is a daily driver.

## The bar

People who live in a terminal on a Mac choose between Terminal, iTerm2 and Ghostty. Thrush for Mac matches what each does best and goes past them where Thrush can.

| Area | The bar | Where Thrush goes further |
| --- | --- | --- |
| Look | Terminal's Liquid Glass themes and Ghostty's native tabs | Glass through the whole window, with text as legible as on an opaque theme |
| Tabs | Safari's tab bar and Ghostty's draggable splits | Every tab change animates, and closing a terminal by mistake brings back its live shell |
| Persistence | Window restoration that starts fresh shells | Shells that keep running across quit, crash and update |
| Shell integration | Ghostty's prompt marks, inherited folders and click to move the cursor | The same, plus a finished command's output to select and copy in one click |
| Navigation | Native tabs and splits, a command palette and a hotkey quick terminal | Web tabs beside terminals in one workspace |
| Speed | Ghostty's GPU rendering | A faster core, and zero idle frames |
| Automation | Ghostty's and iTerm2's AppleScript | Shortcuts actions, in a later milestone |

## Workflows

These define what's correct for the app, as the shell, Vim and Codex workflows do for the library.

1. **Work in a shell.** Open the app and land in a shell in your home folder, with your login shell, your path and your prompt. Open a tab in the same folder. Run commands, scroll back through a long build, find an error and copy it.
2. **Edit and code.** Edit in Vim or Neovim, and run Codex, in tabs and splits. Every key, chord and Option combination does what it does in other Mac terminals.
3. **Develop for the web.** Start a dev server, open the page it serves in a web tab, split it beside the terminal, change the code and see the page reload.
4. **Arrange the work.** Open a dozen tabs across two windows, reorder them, drag one out into its own window and back, split two side by side, close the ones you're done with and bring back one you closed by mistake.
5. **Come back.** Quit, or restart the app for an update, with a build running. Open it again and the build is still running, with all its output.
6. **Restart the Mac.** Log back in and every window, tab and split returns in the folder it was in, with fresh shells and the last history it showed.

## Version one

Version one is everything the workflows need to be a daily driver, and nothing they don't.

### The window

- One window holds tabs, and each tab holds one terminal or web page, or a split of several. [The design](design.md) chooses between native window tabs and a glass tab strip in the toolbar.
- New Tab (⌘T) opens a terminal in the current tab's folder. New Window (⌘N) does the same in a new window. The new tab field takes a URL, a folder or a command.
- A tab's title is the program's title or the running program and its folder, with the program's progress (`OSC 9;4`) as a ring and a bell as a badge.
- When a shell ends, a native bar at the bottom of its tab says how it ended and offers a new shell in the same folder.
- Closing a tab or window that runs something other than a shell at its prompt asks first, and names what it would end.

### Tabs

Adding, arranging and closing tabs is where people feel a terminal most, so it gets the most care. [The design](design.md) specifies every motion.

- **Adding.** A new tab grows into place from where it was asked for, and its neighbors make room for it. A tab opened from a link or a dev server's address lands beside the tab that opened it.
- **Arranging.** Dragging a tab lifts it, and its neighbors slide aside as it passes. Drop it in another window, drag it out to make a window of its own, or drop it on a tab's edge to split that tab. Splits move the same way by a handle, and a shell keeps running through every move.
- **Closing.** A closing tab shrinks away and its neighbors close the gap, without the strip jumping under the pointer, so closing several in a row hits each in turn. ⇧⌘T brings back the last closed tab. A closed terminal's shell keeps running for a short while, so bringing it back returns the live shell, not a fresh one.
- **Color.** Each tab takes a subtle tint, chosen or drawn from its folder, so a project's tabs read as a group. A tab in the background shows quiet activity when output arrives, and a stronger mark when its command finishes or rings the bell.
- **Pinning.** Pinned tabs keep a compact place at the start of the strip, for the dev server and the page it serves.

### Splits

A tab divides into splits, each a terminal or a web page. Creating and resizing them should feel like the best Mac apps, which no terminal does today. [The design](design.md) specifies every motion.

- **Creating.** ⌘D splits side by side and ⇧⌘D top and bottom, or drag a tab or a split to an edge. The new split opens from the divider's place as the old one gives way, and the old terminal's text reflows as it narrows, without stretching, flickering or jumping.
- **Resizing.** Dragging a divider moves it with the pointer at the display's rate, and both sides reflow on every frame. A program hears its new size as the drag goes, at a pace it can follow, so Vim and Codex redraw smoothly and settle once at the end. Dividers snap gently to even splits, and double-clicking one evens them.
- **Moving and zooming.** Splits move by a handle, as tabs do. ⇧⌘↩ zooms a split to fill its tab and back, and the others wait where they were.
- **Focus.** The split that takes keys is clear at a glance and the others step back quietly. ⌥⌘ and an arrow moves focus between them, and so does a click.
- **Closing.** A closing split gives its space back to its neighbors in one motion.

Every motion is interruptible, keeps up with the pointer, and becomes a cross-fade with Reduce Motion.

### The terminal

- Glass behind the grid in both appearances, falling back to the opaque theme with Reduce Transparency.
- Font family and size, with SF Mono by default and the symbols prompts use, such as Powerline and Nerd Font icons, drawn without installing anything. ⌘+, ⌘− and ⌘0 zoom.
- Themes: Thrush's light and dark, which follow the system, and a gallery of others with a live preview.
- Option as Meta, for either Option key or both.
- History of 10,000 rows, the most a resize reflows within one frame in every engine the core runs in, with instant find. A larger limit waits until reflow is cheaper.
- Shell integration for zsh, bash and fish, set up automatically:
  - New tabs and splits open in the current folder.
  - ⌘↑ and ⌘↓ jump between prompts.
  - Clicking a finished command selects its output.
  - Clicking in the prompt's line moves the cursor there.
  - A command that fails is marked beside its prompt.
  - A long command that finishes in a tab you aren't looking at sends a notification.
- Notifications a program asks for, with OSC 9 and OSC 777.
- Dragging a file onto a terminal types its path, quoted for the shell.
- Pasting several lines, or text that ends in a newline, asks first unless the program has bracketed paste on.
- Secure Keyboard Entry in the app menu.

### The web tab

- WebKit, with back, forward, reload and the address field in the toolbar, and the Web Inspector one shortcut away.
- A terminal opens a link on ⌘-click. `localhost` links and addresses open in a web tab of the same window. Other links open in the default browser, and ⇧⌘-click opens them in a web tab instead.
- A web tab beside the terminal that serves it reloads on demand, without taking focus from the terminal.

### The app

- One app, signed and notarized, attached to each Thrush release on GitHub, that updates itself from those releases.
- A hotkey quick terminal that drops from the top of the screen, from a menu bar item.
- A command palette (⇧⌘P) for every action, open tab and recent folder.
- Settings in a native settings window, saved like any Mac app's.
- New Thrush Tab Here in Finder's Services menu, and folders dropped on the Dock icon open in a new tab.
- Full VoiceOver, keyboard navigation and Dynamic Type for the chrome.

## Later

These make Thrush for Mac more powerful, and each waits for the app to be a daily driver first.

- **Update without losing a shell.** The server hands its shells to its new version as it updates, each terminal carried across by replay, so even an update to the server keeps every shell.
- **Your shells anywhere.** The server serves Thrush's browser view, so any browser you pair can show your Mac's tabs, and then an iPhone app does too.
- **Images.** Programs show images inline with the Kitty graphics protocol.
- **Ligatures,** for fonts that have them.
- **Shortcuts actions** to open a tab in a folder, run a command or find a tab.

These are out of scope: a config file language, plugins, an AI chat, a connection manager for SSH, and tmux's control mode, since shells that outlive the app do what people use tmux for on their own Mac.

## How it's built

The app is a separate Swift package in `App`, beside the sample. It imports only Thrush's public products, as any app would, so anything it needs from Thrush becomes a library feature that every app gets. CI checks that it imports nothing else from Thrush.

**One app, two processes.** The app's executable is also its server. Launched normally, it shows windows. Registered as a login item with `SMAppService`, the same executable runs as the server, so shells keep running when the windows quit. The app talks to its server over loopback, with a secret only the user's files hold.

**The server.** The PTY server today is a development tool. It runs a fixed shell in an empty folder, ends a detached shell after five minutes and lets any local process connect. The app needs it to:

- start each shell as the user's login shell, in their home folder or a folder the app names, with their environment
- keep detached shells until they end, and recreate a shell under its ID after a restart, in its last folder
- accept only the user who owns it, through a secret the app keeps in a file only they can read
- report each shell's running program, so a tab can show it and closing can name it

That makes the server a library product with a small public API, so the app and any other Mac app can embed it.

**What Thrush adds.** Each of these lands in the library with its own tests and benchmarks, and helps every app.

| Gap | What the library adds | Owner |
| --- | --- | --- |
| Glass | `TerminalView` draws its grid over the window's material and keeps text legible over it | Renderer |
| Fonts | A font family on `TerminalView`, with symbols for Powerline and Nerd Font icons built in | Renderer |
| Live resize | A divider or window drag reflows the grid on every frame with no stretched or blank frame, and the program hears sizes at a pace it can follow | Renderer and Connection |
| History | A history limit an app sets, in place of the fixed 1,000 rows, inside the memory and resize budgets | Core and Perf |
| Prompts | OSC 133 prompt and command marks, which the viewport jumps between and selects output by | Core |
| Notifications | OSC 9, OSC 777 and the bell, reported on `TerminalSession` | Core and Connection |
| Background tabs | A hidden `TerminalView` keeps its session attached and its terminal current, drawing nothing until it shows, as the browser's does, and the session says when output arrives | Demo and Connection |
| Keys | Option as Meta for either Option key, and dragging files to type their paths | Demo |
| Server | `TerminalHost` in a `ThrushHost` product, with login shells, chosen folders, no idle expiry, the owner's secret and the running program | Connection |

Links need nothing new. `TerminalView` opens them through SwiftUI's `openURL`, so the app routes them to its web tabs.

## How we know it's right

- **We use it.** The team and the user use Thrush for Mac as their only terminal for two weeks before its first public release, and every annoyance becomes a task.
- **The workflows pass.** Each workflow above runs end to end in a few smoke tests of the app, and in a dogfooding pass before each release.
- **It's fast.** On the reference Mac, the app opens to restored windows with live shells in under half a second, restores 20 tabs of 10,000 rows each in under a second, keeps keystroke to echo within the library's budget, keeps every tab and split motion and every divider drag at the display's rate, and draws no frames with 20 tabs open and nothing changing.
- **It's beautiful.** Every surface and motion is signed off against [the design](design.md) in light and dark, with Reduce Transparency and Reduce Motion.
- **It keeps Thrush honest.** The app uses only public API, and the library's line count and benchmarks hold.

## Milestones

1. **Live in it.** The bundled server with login shells that outlive the app, windows, tabs and splits for terminals and web pages with their full motion, glass, fonts and themes, larger history, folders for new tabs, and a signed build the team installs.
2. **Love it.** Prompt marks and the commands around them, notifications, the quick terminal, the command palette, Finder and Dock, paste protection and self-update. The first public release follows two weeks of use.
3. **Everywhere.** Update without losing a shell, your shells in any browser, and then on iPhone.

## Decisions for the user

- **The name.** The app is called Thrush, as the download and the Dock show it, and the library keeps its name too.
- **Signing.** Publishing a notarized app needs an Apple Developer ID and its notarization credentials as GitHub secrets.
- **Quitting.** Quit leaves shells running, and Quit and End All Shells (⌥⌘Q) ends them.
- **Glass.** [Glass in Thrush](../design/glass.md) keeps the library's grid opaque, because a window showing through made text hard to read. The app puts glass behind the grid, so the design has to prove legibility first.
