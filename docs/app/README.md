# Thrush for Mac

Thrush for Mac is the terminal we build on Thrush and use every day. It aims to be the most beautiful, modern and powerful terminal on the Mac, and to show what Thrush makes possible. It's one app you download from this repository's releases, with the server that keeps your terminals bundled inside it.

It's also Thrush's most demanding consumer. Living in it every day finds what no test does, and each thing that gets in the way becomes a workflow the library serves. [The design](design.md) shows how it looks.

## What makes it Thrush's

Every Mac terminal runs programs in a window. Thrush for Mac is built around what only Thrush does.

- **Your terminals outlive the app.** The bundled server keeps every terminal running when you quit, when the app crashes and when it updates. Open the app again and every window, tab and split comes back with its terminal still running, its history included, through [replay](../emulator.md). You get what tmux gives you without learning tmux.
- **A workspace, not just a terminal.** A tab holds terminals and web pages, so the web apps you use and the pages you read live beside your terminals. Run a dev server in one tab and its page opens in the next, or beside it in a split. A link a program prints opens in a tab of the same window, and the address a dev server prints becomes a button that opens it.
- **Fast everywhere it counts.** Thrush's core outruns the cores other terminals use. The app launches straight into live terminals, scrolls at the display's rate and sits at zero frames when nothing changes.
- **Motion that means something.** Copied text glows, a find match pops and deleted text fades, so you see what happened without looking for it. Tabs move like things you can hold.
- **Your terminals anywhere, later.** The same server can show your Mac's terminals in any browser, through Thrush's browser view, and on your iPhone. That comes after the Mac app is a daily driver.

## The bar

People who live in a terminal on a Mac choose between Terminal, iTerm2 and Ghostty. Thrush for Mac matches what each does best and goes past them where Thrush can.

| Area | The bar | Where Thrush goes further |
| --- | --- | --- |
| Look | Terminal's Liquid Glass themes and Ghostty's native tabs | Glass through the whole window, with text as legible as on an opaque theme |
| Tabs | Safari's tab bar and Ghostty's draggable splits | Every tab change animates, and closing a terminal by mistake brings it back still running |
| Persistence | Window restoration that starts every terminal afresh | Terminals that keep running across quit, crash and update |
| Shell integration | Ghostty's jumps between commands, inherited folders and click to move the cursor | The same, plus a finished command's output to select and copy in one click |
| Navigation | Native tabs and splits, a command palette and a hotkey quick terminal | Web tabs beside terminals in one workspace |
| Speed | Ghostty's GPU rendering | A faster core, and zero idle frames |
| Automation | Ghostty's and iTerm2's AppleScript | Shortcuts actions and a `thrush` command, in a later milestone |

## Workflows

These define what's correct for the app, as the shell, Vim and Codex workflows do for the library.

1. **Work in a terminal.** Open the app and land in your login shell in your home folder, with your path and your prompt. Open a tab in the same folder. Run commands, scroll back through a long build, find an error and copy it.
2. **Edit and code.** Edit in Vim or Neovim, and run Codex, in tabs and splits. Every key, chord and Option combination does what it does in other Mac terminals.
3. **Develop for the web.** Start a dev server, open the page it serves in a web tab, split it beside the terminal, change the code and see the page reload.
4. **Arrange the work.** Open a dozen tabs across two windows, reorder them, drag one out into its own window and back, split two side by side, close the ones you're done with and bring back one you closed by mistake.
5. **Come back.** Quit, or restart the app for an update, with a build running. Open it again and the build is still running, with all its output.
6. **Restart the Mac.** Log back in and every window, tab and split returns in the folder it was in, with a fresh login shell in each terminal and the last history it showed.
7. **Use the web.** Keep the web apps you use, such as mail, chat and music, in tabs beside your terminals, and stay signed in across quits and restarts. Follow a link that opens a new window, sign in through another site's window, download a file, join a call with your camera and play music from a streaming service.

## Version one

Version one is everything the workflows need to be a daily driver, and nothing they don't.

### The window

- One window holds tabs in a glass strip in its toolbar, and each tab holds one terminal or web page, or a split of several.
- New Tab (⌘T) opens a terminal in the current tab's folder at once, and New Window (⌘N) does the same in a new window. ⌘L opens a field in the toolbar that takes a URL, a folder or a command, opens it in a new tab, and lists your favorite and recent pages and folders as you type. A click on a page's address edits it in place.
- A tab's title is the program's title, or else the running program, or else the folder at the prompt, with the program's progress (`OSC 9;4`) as a ring and its bell as a mark. A double-click on the title, or Rename Tab, edits it in place, and a title you give a tab wins over any program's and outlives a restart. Clearing it brings the automatic title back.
- When a terminal's program ends, however it ends, its split closes, so typing `exit` closes it. A tab closes with its last split, and a window with its last tab.
- Closing a tab or window that runs something other than a shell at its prompt asks first, and names what it would end.

### Tabs

Adding, arranging and closing tabs is where people feel a terminal most, so it gets the most care. [The design](design.md) specifies every motion.

- **Adding.** A new tab grows into place from where it was asked for, and its neighbors make room for it. A tab opened from a link or a dev server's address lands beside the tab that opened it.
- **Arranging.** Dragging a tab lifts it, and its neighbors slide aside as it passes. Drop it in another window, drag it out to make a window of its own, or drop it on a tab's edge to split that tab. Splits move the same way by a handle, and a terminal keeps running through every move.
- **Closing.** A closing tab shrinks away and its neighbors close the gap, without the strip jumping under the pointer, so closing several in a row hits each in turn. ⇧⌘T brings back the last closed tab. A closed terminal keeps running for a short while, so bringing it back returns it as it was, not a fresh one.
- **Color.** Each tab takes a subtle tint in one of the theme's hues, drawn from its project, the nearest folder above it with a `.git`, so a project's tabs read as a group. Tab Color sets one by hand. A tab in the background shows quiet activity when output arrives, and a stronger mark when a command that ran for 10 s or more finishes, when a command fails or when the bell rings.
- **Pinning.** Pinned tabs keep a compact place at the start of the strip, for the dev server and the page it serves.

### Splits

A tab divides into splits, each a terminal or a web page. Creating and resizing them should feel like the best Mac apps, which no terminal does today. [The design](design.md) specifies every motion.

- **Creating.** ⌘D splits side by side and ⇧⌘D top and bottom, or drag a tab or a split to an edge. The new split opens from the divider's place as the old one gives way, and the old terminal's text reflows as it narrows, without stretching, flickering or jumping.
- **Resizing.** Dragging a divider moves it with the pointer at the display's rate, and both sides reflow on every frame. A program hears its new size as the drag goes, at a pace it can follow, so Vim and Codex redraw smoothly and settle once at the end. Dividers snap gently to even splits, and double-clicking one evens them.
- **Moving and maximizing.** Splits move by a handle, as tabs do. Maximize Split (⇧⌘↩) fills the tab with one split and Restore Split puts it back, and the others wait where they were.
- **Focus.** The split that takes keys is clear at a glance, with its handle in the tab's tint and lighter glass, and the others step back without dimming their text. ⌥⌘ and an arrow moves focus between them, and so does a click.
- **Closing.** A closing split gives its space back to its neighbors in one motion.

Every motion is interruptible, keeps up with the pointer, and becomes a cross-fade with Reduce Motion.

### The terminal

- Glass behind the grid in both appearances, falling back to the opaque theme with Reduce Transparency.
- Font family and size, with SF Mono by default and the symbols prompts use, such as Powerline and Nerd Font icons, drawn without installing anything. Zoom In, Zoom Out and Actual Size (⌘+, ⌘− and ⌘0) step the focused split's font size a point from the Settings size or back to it, so a change in Settings still moves it. A split made from it starts at its size, and the workspace keeps it.
- Themes: Thrush's light and dark, which follow the system, and a gallery of others with a live preview. Solarized, Gruvbox, Catppuccin, Rosé Pine, Tokyo Night, GitHub and One follow the system too, and Dracula and Nord are dark. Each ships with its license, and its colors are the originals. One rule deepens any ink that falls short over the glass as the theme loads, Thrush's own included, so no theme is a hand-edited copy.
- Option as Meta, for either Option key or both.
- History of 10,000 rows, the most a resize reflows within one frame in every engine the core runs in, with instant find. A larger limit waits until reflow is cheaper.
- The shell new terminals start, your login shell unless Settings names another.
- Shell integration for zsh, bash and fish, set up automatically:
  - New tabs and splits open in the current folder.
  - ⌘↑ and ⌘↓ jump between commands.
  - A click beside a finished command selects its output, and so does Select Output (⇧⌘A).
  - In zsh, clicking in the line you're typing moves the cursor there.
  - A command that fails is marked beside its prompt.
  - A long command that finishes in a tab you aren't looking at sends a notification.
- Notifications a program asks for, with OSC 9 and OSC 777.
- Dragging a file onto a terminal types its path, quoted for the shell.
- Pasting several lines, or text that ends in a newline, asks first unless the program has bracketed paste on.
- Secure Keyboard Entry in the app menu.

### The web tab

- WebKit, with back, forward, reload and the address in the toolbar, which stay in sight on a wide row and wait for the pointer on a crowded one, and Safari's Web Inspector for every page.
- It browses as Safari does. Sites see Safari, sign-ins last across quits and restarts, a link that opens a window opens a tab beside its page, and a sign-in window opens over its page and closes when it's done.
- Downloads go to the Downloads folder, a site asks before it uses the camera, microphone or location, video plays full screen, and protected music and video play.
- A terminal opens a link on ⌘-click, in a web tab of the same window. ⇧⌘-click opens it in the default browser instead.
- A web tab beside the terminal that serves it reloads on demand, without taking focus from the terminal.

### The app

- One app, signed and notarized, attached to each Thrush release on GitHub, that updates itself from those releases.
- A hotkey quick terminal that drops from the top of the screen, from a menu bar item.
- A command palette (⇧⌘P) for every action, open tab, and favorite or recent folder.
- Settings in a list under the gear in the strip's corner, and in the palette, saved like any Mac app's.
- New Thrush Tab Here in Finder's Services menu, and folders dropped on the Dock icon open in a new tab.
- Full VoiceOver, keyboard navigation and Dynamic Type for the chrome.

## Later

These make Thrush for Mac more powerful, and each waits for the app to be a daily driver first.

- **Update without losing a terminal.** The server hands its terminals to its new version as it updates, each carried across by replay, so even an update to the server keeps every terminal running.
- **Your terminals anywhere.** The server serves Thrush's browser view, so any browser you pair can show your Mac's tabs, and then an iPhone app does too.
- **Images.** Programs show images inline with the Kitty graphics protocol.
- **Ligatures,** for fonts that have them.
- **Shortcuts actions** to open a tab in a folder, run a command or find a tab, and a `thrush` command that lets programs and agents do the same from a terminal.

These are out of scope: a config file language, plugins, an AI chat, a browser's extensions, sync, saved passwords and passkeys, a connection manager for SSH, and tmux's control mode, since terminals that outlive the app do what people use tmux for on their own Mac.

## How it's built

The app is a separate Swift package in `App`, beside the sample. It imports only Thrush's public products, as any app would, so anything it needs from Thrush becomes a library feature that every app gets. CI checks that it imports nothing else from Thrush.

**macOS 27 and nothing older.** The app requires macOS 27 and checks for no earlier version. Wherever macOS already does something, such as glass, scroll edge effects, a page's safe area under the toolbar, the find bar, menus, settings, restoration and VoiceOver, the app uses the system's own API and behavior, so it feels like the best Mac apps do. It builds its own only where the system offers nothing, and says why where it does. It makes one private call, in WebKit rather than Thrush: `_setBackgroundColor:` paints a web view's own background in its page's color, which is the strip's row above a page at its top, since WebKit only paints its own gray or white there. On a macOS without it the row shows that band, and the page capture test fails on it.

**One app, two processes.** The app's executable is also its server. Launched normally, it shows windows. Registered as a login item with `SMAppService`, the same executable runs as the server, so terminals keep running when the windows quit. The app talks to its server over loopback, with a secret only the user's files hold.

The app picks the server's port and secret the first time it runs and keeps them in `Server.json`, so its windows attach at once and their clients retry until the server answers. launchd starts the login item at login and after a crash, but not after Quit and Close All Terminals, so the next launch asks launchd to start it again. A server the app started itself would count as the app's, and the Dock would offer to stop it after the app quits. launchd runs only the build that registered the login item, so a build signed differently registers it again. When the person turns the login item off, the app runs the server as a process of its own that outlives it. Programs run under Thrush's name, so a program that opens a folder macOS protects, such as Desktop, waits on the system's prompt to allow it.

**Updates.** The app looks at Thrush's latest release on GitHub when it opens and once a day, downloads its `Thrush.zip` in the background, and takes it only when it satisfies the running app's designated requirement, so only an app signed as this one is can replace it. It swaps its bundle as it quits, and Restart to Update opens the new version once the old one has ended. The server keeps running from the old version's executable, and the new app knows it by its arguments, since the swap takes its executable's path, so every terminal stays where it was. A build signed ad hoc requires its own hash, so it never updates itself. Handing the terminals to the new version's server waits for [later](#later).

**The server.** The server is `TerminalServer`, a library product with a small public API, so the app and any other Mac app can embed it. It starts each terminal with the user's login shell or a shell the app names, and their environment, in their home folder or a folder the app names. It keeps detached terminals until their programs end, and accepts only the user who owns it, through a secret the app keeps in a file only they can read. The app still needs it to:

- report each terminal's running program, so a tab can show it and closing can name it
- recreate a terminal under its ID after a restart, in its last folder
- start a terminal in the shell the app names, and set up zsh, bash and fish to mark commands

**What Thrush adds.** Each of these lands in the library with its own tests and benchmarks, and helps every app.

| Gap | What the library adds | Owner |
| --- | --- | --- |
| Glass | `TerminalView` draws its grid over the window's material and keeps text legible over it | Renderer |
| Fonts | A font family on `TerminalView`, with Powerline separators built in and Nerd Font icons drawn from Symbols Nerd Font Mono when the font lacks them. The library finds that font by name, and Thrush for Mac bundles it with its notices | Renderer |
| Live resize | A divider or window drag reflows the grid on every frame with no stretched or blank frame, the program hears sizes at a pace it can follow, and the client reports the grid's size as it changes | Renderer and Connection |
| History | A history limit an app sets, in place of the fixed 1,000 rows, inside the memory and resize budgets | Core and Perf |
| Commands | ThrushCore keeps OSC 133 command marks on the row where each command's prompt and output start, and its viewport jumps between commands and selects a command's output. `TerminalView` draws the command bar with a failed command's mark, jumps with ⌘↑ and ⌘↓, selects with a click on the bar, and takes `selectOutput:` from an app's menu | Conformance |
| Notifications | OSC 9, OSC 777 and the bell, reported on `TerminalClient` | Core and Connection |
| Background tabs | A hidden `TerminalView` keeps its client attached and its terminal current, drawing nothing until it shows, as the browser's does, and the client says when output arrives | Demo and Connection |
| Keys | Option as Meta for either Option key or both, as `optionAsMeta` on the Mac's `TerminalView`, and dragging files to type their paths. iPhone hardware keyboards and the browser view keep Option for typing until someone needs Meta there | Demo |
| Server | `TerminalServer` in a `ThrushServer` product, with login shells and folders the app chooses, shell integration, no idle expiry, the owner's secret and the running program | Connection |
| Ended terminals | That a terminal's program ended, and how, reported on `TerminalClient` | Connection |

Links need nothing new. `TerminalView` opens them through SwiftUI's `openURL`, so the app routes them to its web tabs.

## How we know it's right

- **We use it.** The team and the user use Thrush for Mac as their only terminal for two weeks before its first public release, and every annoyance becomes a task.
- **The workflows pass.** Each workflow above runs end to end in a few smoke tests of the app, and in a dogfooding pass before each release.
- **It's fast.** The app's own benchmark measures it on the reference Mac. It plays a scripted run of every motion from the command line, at real speed with a half-second rest between motions, and reads the app's own frame timestamps. Every bar holds first with 5 tabs open, the most a person keeps, and the first milestone gates on that. Then the same bars hold with 20, which the benchmark plays too:
  - The app draws its restored windows in under 300 ms, their terminals take keys in under half a second, and their tabs of 10,000 rows each restore in under a second.
  - A key, click or shortcut changes the screen in the next frame, and a keystroke's echo draws within the library's budget.
  - Every tab and split motion, divider drag, window resize and the quick terminal's summon and dismiss finishes each frame's work in under 8.3 ms, so it holds 120 Hz, with no dropped frame in a scripted minute of each. The reference Mac's display runs at 60 Hz, so the user confirms 120 Hz on a ProMotion display before each release, as with the iPhone passes.
  - With nothing changing, the app draws no frames and uses no CPU, and a hidden tab streaming a build costs less than a shown one.
  - Tabs of build output at 80 columns, each with 10,000 rows of history, take under 250 MiB in the app and under 250 MiB in its server.
- **It's polished.** Every surface and motion is signed off against [the design](design.md) in light and dark, with Reduce Transparency and Reduce Motion, from recordings of the benchmark's scripted run stepped through frame by frame, so the frames signed off are the frames measured. A frame that stretches, flickers, jumps or lags the pointer is a bug, and the app is held to the best Mac apps rather than to other terminals.
- **It keeps Thrush honest.** The app uses only Thrush's public API, and the library's line count and benchmarks hold.
- **It's minimal.** The app's code meets the core's bar. Each type is a noun from this spec or [the design](design.md), or a mechanism a reader already knows, and each concept has one word across the menus, the docs and the code. Each piece of state lives in one place, nothing is left over from an approach the app moved past, and the folders follow the nouns, so a reader finds a surface's code by its name. Each test proves something no other check does, and its name says what. The first milestone ends with a pass that holds the app, and everything it added to the library, to this bar.

## Milestones

1. **Live in it.** The bundled server with terminals that outlive the app, windows, tabs and splits for terminals and web pages with their full motion, glass, fonts, Thrush's light and dark themes, larger history, folders for new tabs, Option as Meta, and a local build the team installs.
2. **Love it.** Web tabs that browse as Safari does, commands to jump between and select, notifications, the quick terminal, the command palette, the theme gallery, Finder and Dock, and paste protection. After it the app is signed and notarized and updates itself, and the first public release follows two weeks of use.
3. **Everywhere.** Update without losing a terminal, your terminals in any browser, and then on iPhone.

## Decisions for the user

- **The name.** The app is called Thrush, as the download and the Dock show it, and the library keeps its name too.
- **Signing.** Publishing a notarized app needs an Apple Developer ID and its notarization credentials as GitHub secrets. Builds signed for a test prove the updater, and the first signed release must show what they can't:
  - The app the update puts in place passes notarization and Gatekeeper, and opens without asking.
  - The app replaces itself in /Applications, which macOS allows without asking only when both versions share a Developer ID.
  - The server's login item keeps its approval across versions.
  - The app finds the release on GitHub and downloads its `Thrush.zip`.
- **Quitting.** Quit leaves terminals running, and Quit and Close All Terminals (⌥⌘Q) closes them.
- **Glass.** [Glass in Thrush](../design/glass.md) keeps the library's grid opaque, because a window showing through made text hard to read. The app puts glass behind the grid, and [the design](design.md#glass) measures every ink at 4.5:1 or better over the worst backdrop.
