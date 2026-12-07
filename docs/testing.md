# Testing Thrush

Every check in Thrush belongs to one of five layers. Each layer catches what the ones before it can't reach, so a failure shows up in the cheapest layer that can see it.

| Layer | What it catches | Command | When it runs |
| --- | --- | --- | --- |
| [Unit tests](#unit-tests) | The emulator, conformance with the reference, the client, the renderer and the AppKit and UIKit views | `swift test`, `scripts/test-ios.sh`, `scripts/sync-conformance.sh` | Every push and pull request |
| [Integration tests](#integration-tests) | Apple's WebSocket client against scripted peers, the standalone server with real shells, the WebAssembly package, the browser view against the Mac view and as a page uses it, and the sample built from the public product alone | `scripts/test-integration.sh`, `scripts/test-wasm.sh`, `scripts/test-browsers.sh` | Every push and pull request, and the WebAssembly package's and the browser view's when the core, the renderer or the package changes |
| [End-to-end tests](#end-to-end-tests) | Smoke tests of what only the platform shows: the system keyboard, gestures and turns on iPhone, links handed to the browser, the Mac window's lifetime, and Bash, Vim and Codex on real PTYs | `scripts/test-e2e.sh` | Before a release, and on a branch that changes what one covers |
| [Benchmarks](../Benchmarks/README.md) | Core throughput, resize and replay, and the comparison with other cores | `swift run -c release ThrushBench` | ThrushBench on every push and pull request, the rest on demand |
| [Dogfooding](#dogfooding) | What a person sees using a change, the basics a person does in any terminal, run in the sample apps, and what a person judges best on a device: VoiceOver speech, typing, legibility, memory and energy | The sample app on the Mac and in the iPhone Simulator, Chrome and Safari, then a physical iPhone and Toy Box's TestFlight build | Each view change, and each release candidate |

The layers share `Tests/Fixtures`: recordings of real programs on real PTYs, and the screens the [pinned reference](../Tests/Fixtures/reference/README.md) emulator shows at each of their checkpoints. Expected output always comes from outside Thrush.

Run everything from the repository root with the full Xcode toolchain, `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`. A failing test prints what it expected and what it got.

`scripts/test-browsers.sh`, `scripts/test-ios.sh` and `scripts/test-e2e.sh` each take the whole Mac, so they run one at a time. A second one waits for the first and says so, rather than both starving for cores and timing out. The lock goes with the run that held it, however it ends. To queue other heavy work behind the same lock, run it through `scripts/heavy-lock.sh`, as in `scripts/heavy-lock.sh swift test`. Taking the lock with `lockf` yourself deadlocks any of the three scripts inside it, and `lockf` without `-k` deletes the file, so two runs go at once.

CI and the WebAssembly package workflow also run when dispatched, such as `gh workflow run ci.yml --ref main`, which checks a commit again without a push. A check passes only on Thrush's behavior when it passes run after run on the same commit, so that's how a flake fix is proven.

## Unit tests

`swift test` runs five targets on the Mac. The two core targets test the same emulator and differ in who writes the expected state. A person writes it in `ThrushCoreTests`, and the reference writes it in `ThrushConformanceTests`.

- `ThrushCoreTests` writes bytes to the emulator and checks its screen, cursor, modes, history and replies by hand, and how the viewport scrolls, selects and finds links over them. It holds what the reference can't witness, such as Thrush's own keyboard, pasteboard and replay behavior and how often the screen changes. A recording must reach the same state at every checkpoint whether it arrives whole, byte by byte or in its recorded chunks.
- `ThrushConformanceTests` runs every [conformance case](../Tests/Fixtures/reference/conformance/README.md), from each control function to real programs and seeded random streams, through ThrushCore and compares the complete state with the reference's, showing both grids side by side when they differ.
- `ThrushProtocolTests` holds the protocol's decisions as tables. `ClientState`, which every client runs, and `ServerState`, which every server runs, each hear an event and answer with the actions they take. So attach, resume, takeover, reclaim, expiry, held input, retries, resize, catch-up, close and exit are each proved once, for native and browser clients and both servers.
- `ThrushTests` covers how the native client carries out those actions over real sockets and an app's own PTY, the Metal renderer and the AppKit view.
- `ThrushServerTests` covers what `TerminalServer` decides without a shell, such as the environment a login shell starts from. The pty integration proves the rest against real shells.

`scripts/test-ios.sh` runs the UIKit and Metal tests on an iOS 27.2 simulator, the one whose UDID you pass or an iPhone Duo named "Thrush tests" that it creates when needed. It builds the package sources, shader and recordings in an isolated test scheme and keeps the Xcode result under `.build/ios/$udid/Logs/Test`.

`scripts/sync-conformance.sh` checks that the conformance cases still match what the reference produces and that a terminal resumed from Thrush's replay, in ThrushCore and in the reference, shows what the live terminal shows. Then it runs the conformance tests. After a change to the reference or the recordings, `--write` regenerates them. It needs the reference installed once with `bun install --cwd Tests/Fixtures/reference --frozen-lockfile`.

## Integration tests

`scripts/test-integration.sh` runs four parts. Name one or more to run only those.

- `websocket` serves the integration client from Bun. The client uses the URLSession WebSocket an app does. One peer plays the first-bytes recording and checks the whole exchange on the wire. Another takes it through ten attachments: fresh shells, detach and return, takeover, reclaim, the idle timeout, in-band replay, recovery, explicit close and exit. Along the way it checks what only the native driver does: a write URLSession can't confirm, keys held through retries and encoded under the modes the replay restores, and a retry the app hides.
- `workflows` plays the recorded [shell, Vim and Codex workflows](../Tests/Fixtures/reference/workflows/README.md) to the client, which must match the reference at every checkpoint.
- `pty` drives the standalone server's [real shells](#real-shells).
- `sample` builds the [sample app](../README.md#try-the-sample-app), a separate package that depends only on the `Thrush` product, for Mac and iPhone Simulator, and links it for iPhone. `scripts/build-app.sh` fails the build if the sample, or Thrush for Mac, reaches Thrush any other way: by importing a module no product holds, through `@testable` or `@_spi`, or with a file linked in from outside. CI also builds it for Mac with only Command Line Tools, which have neither a Metal compiler nor the SwiftUI macros, as some apps do.

`scripts/test-wasm.sh` builds the WebAssembly package with the swift.org Swift 6.4.2 toolchain and its Wasm SDK. The build fails when what a page loads to show a terminal, the view's module and an entry point's JavaScript, gzips to more than the 168 KB [R9](plan.md#requirements-and-acceptance) allows. It gzips with pako, zlib written in JavaScript, so a Mac prints the number CI does. Through every program capture, both of its modules must return the same replies as native ThrushCore, the core's module the same replays and the view's the same frames, byte for byte. The frames follow each capture, then scroll up through its history in steps that land between rows, and draw it once more unfocused in the light theme. The packed tarball then installs, type-checks and runs under Bun, under Node 22.18 or later and as a Bun-compiled binary, and in each its `TerminalServer` must start, resume, hand over and end shells, catch up a socket that falls behind and hand each new shell its shell and environment, over stand-in sockets and programs. Before any of that, the package's TypeScript must be formatted, lint clean and type-check with the latest Bun canary, which CI installs with setup-bun. [Wasm/build.ts](../Wasm/build.ts) lists what the build needs.

`scripts/test-browsers.sh` compares the browser view with the Mac view, using the module `Wasm/build.ts` wrote. The Mac view draws every program capture at each checkpoint, in the dark and light themes, along with the font faces the Mac drew with. Then Playwright opens Chromium and WebKit, for Chrome and Safari, and each draws the same frames with WebGL2. Playwright's WebKit stands in for Safari, since Playwright can't drive Safari itself. A pixel differs when a channel is more than 56 apart, and no frame may differ on more than 0.5% of its pixels. Then each browser draws the btop, Claude and decorations captures with Menlo, the font apps bring most often, and those frames must differ between the two on under 0.5% too. That tests the view's measuring on a font Core Text never measured. Name browsers to run only those, and pass `--all` to keep every frame. Each frame that differs goes to `.build/browser/<browser>/<other>` as an image of the other frame, the browser's and where they differ, side by side.

Then each browser loads `thrush` from the package and runs the browser view's smoke tests in [view.ts](../Wasm/test/browser/view.ts), along the paths a person takes with Playwright's keyboard, mouse and touch screen: the grid in a padded element, typing, keys and paste, selecting and copying, links, history, the title, directory and progress a program sets, find, composition, a hidden and a disposed view, the text's ink, and on a touch screen the key row, a link's tap, a mouse that still acts as a mouse and a page the browser pans above the keyboard. The page serves a strict Content Security Policy, so every check runs under it, and anything it refuses fails them. Each check proves what the view does with the page's events, and the core's tests prove what the terminal answers.

Last, each browser checks the package's `TerminalClient` against a `TerminalServer` that keeps a real Bash. A page's client connects and its shell answers what it types. Its socket drops, and the client must resume the same shell, which must answer again. While it waits, a spinner labeled “Reconnecting” must be the font's size, centered on the cursor's cell, and go once the client connects. A second page with the same ID must take the shell over and the first report itself disconnected, and a click in the first must take it back. Closing the first page's client must end the shell. These prove the client against a real shell and the browser's own WebSocket. The protocol's state tests prove every other branch.

### Real shells

The `pty` part starts `thrush-server`, which runs `TerminalServer`, on loopback with a private home and work directory, and removes its data when it finishes. It writes what it measured to `.build/benchmarks/pty-smoke.json`.

- **Numbered logs.** A real shell prints a fresh nonce, then a producer writes 64-byte numbered lines to an 80 × 24 PTY and waits for a second attachment to acknowledge its final screen. One client reads at 1 MiB/s and another takes an 8 MiB burst. A third is stopped while the shell finishes the burst and exits, and resumes a second later. The server must replay its final screen before exit, and the same ID must then start a fresh shell. An independent check reads the markers to locate any loss and compares all 24 rows, live and after reattach.
- **Resizes.** A program paints every row of the alternate screen when asked and ignores SIGWINCH, as many simple programs do. Each resize goes out while the client still holds a frame written for the old grid. The grid shrinks from 80 × 24 to 40 × 12, grows to 60 × 30 and then 100 × 20 before the first answer, and shrinks to 80 × 10. The live terminal must keep its grid until the server's answer arrives, and after each step a fresh attachment's replay must equal the live screen.
- **A client with no ID.** Its shell writes its process ID, and the view hides. The process must be gone within 5 seconds.
- **A full server.** A second server keeps one shell with `--limit 1` and has a secret. While one client holds it, a second client must report `.full` and keep trying, then connect once the first closes its shell.
- **Start folders and shells.** A shell whose URL names a folder with a space in its name must write a file there, and one whose folder is missing must write it in the server's work folder instead. A URL that names `/bin/bash` must start bash, and one that names a folder or a missing file must start the server's shell.
- **Shell integration.** zsh, bash 3.2 and a bash 5.1 or later from Homebrew, when there is one, run under the server's scripts, with startup files that break autoload, set nounset and draw the prompt on two lines in zsh, and set -u and take the script's working names in bash 3.2. Each must report its folder through a name that needs percent-encoding and mark every prompt, and zsh and bash 5 each command's start and end, which the client must hear, and whether it failed, after `false`, `true` and `printf x`. Output without a final newline must keep its row, and ⌃L must move the prompt's mark to the top, where the next command's end lands. zsh's prompt, 53 columns wide, must show once with the output above it intact as the grid narrows to 40 columns, at a fresh client's replay and as that client widens it again. It must also come through four bursts of 84 grids 8 ms apart, narrowing to 40 columns and widening to 80 twice, as a split motion sends, with a prompt that takes 20 ms to draw, as one that reads a repository's status does. A client's command must run once at the first prompt, marked or not.
- **Endings.** A shell that exits with a failure and one a signal ends must each close their client. A shell's supervisor, started on its own PTY, must exit normally once a signal ends its shell, since ending by the same signal would make macOS report the app as crashed.
- **The secret.** A WebSocket request with no secret or a wrong one must get no upgrade, and the same request with the secret must get one.

To use the server with the sample app or your own client, give it an empty data directory and a loopback port. Port zero picks a free one and prints the origin. Control-C stops the server and leaves its data for inspection.

```sh
swift run -c release thrush-server --port 3129 --data-dir "$(mktemp -d)" --shell /bin/sh
```

## End-to-end tests

ThrushE2E is the internal app that tests Thrush in the [sample app](../README.md#try-the-sample-app)'s own window. It compiles the sample's `ShellWindow.swift` by path, hands its `TerminalView` a package-scoped probe and adds the recorded screens and captures around it. Nothing it adds is public API.

```sh
scripts/build-app.sh e2e mac
scripts/build-app.sh e2e simulator
```

The Mac app is `.build/e2e/mac/Thrush.app`. The iPhone app at `.build/e2e/simulator/Thrush.app` installs as `app.thrush.e2e`. Pass `--endpoint` with the http or ws base URL of a server, and the app hands it to the sample as its `server` default.

`scripts/test-e2e.sh mac|iphone|live|app TEST` runs one test on your Mac and keeps its captures, checks and logs in `.build/e2e/results/PLATFORM-TEST`. Options after the test go to its runner. The [E2E workflow](../.github/workflows/e2e.yml) runs the same command on a disposable hosted runner and uploads that folder as an artifact. Each test has a limit of about twice its slowest passing run, so a test that hangs fails in its own step, and its job still uploads the folder and shuts down any phone the test left running. A failing test ends its output with the first failure, including the first assertion or compiler error from the log it read, and the folder to look in.

```sh
scripts/test-e2e.sh iphone links
gh workflow run e2e.yml --ref BRANCH -f test="iphone links"
```

The runners live in `Tests/E2E` by platform, and the XCUITest checks in `Tests/E2E/UITests`, apart from Thrush for Mac's. When an XCUITest check fails, its folder keeps XCTest's recording of the screen through that test as `TEST.mp4`, named for the test method. When the app stops answering XCTest, such as a launch that never loads accessibility, the folder also keeps XCTest's spindump of it as `TEST-spindump.txt`, which shows whether the app's main thread was busy in Thrush or waiting on the system.

### Recorded screens

The mock server, `bun Tests/E2E/peers/mock-server.ts`, plays a recorded test on port 9138.

| Test | Shows |
| --- | --- |
| `shell` | The numbered build log from the design study |
| `prompt` | The first prompt alone |
| `log` | A recorded compiler log |
| `vim` | A recorded scratch-file Vim session |
| `editor` | A styled Swift buffer |
| `glyphs` | Wide glyphs with a selection |
| `styles` | Every text style, including blinking and concealed text |
| `colors` | A program that asks for the terminal's background, then sets the opposite canvas |
| `links` | The links an `rg` search and Claude Code's trust prompt send, and the web address `gh browse` prints as plain text |

Pass `--test` and `--appearance system|dark|light` to the app. On iPhone, `--hide-keyboard` starts with the keyboard dismissed.

```sh
open -n .build/e2e/mac/Thrush.app --args --test editor --appearance light
xcrun simctl launch --terminate-running-process "$udid" app.thrush.e2e --test glyphs --appearance dark
```

### iPhone

Each iPhone test runs on a disposable iPhone Duo with its own mock server. A new phone's first install gets up to ten minutes, since the phone checks every system bundle in the runtime first. If the phone shuts down under a test, `live simulator` included, the runner keeps what the Mac and the phone logged about it and the run's crash reports, and a crash of the Mac's simulator host fails the test saying so.

A screenshot that hangs past its limit is the Mac's simulator render server, not the app, so the runner keeps the Mac's log of it, waits up to 5 minutes for the Mac to answer, and takes it once more. Neither the hang nor the wait counts against the test's own waits, and a second hang in the same capture fails it.

- `interactions` drives the app with XCUITest in the dark appearance, over a log that fills the screen down to its prompt, with the keyboard up. Typing at the prompt must keep it just above the key row. A turn there and back must keep it there with the view at the latest. The key row's modifier key must arm Control, so the keyboard's C sends Ctrl-C, which the shell echoes, and disarm once used. A long press must select a word and show the edit menu's Copy. A long press on a log line's "compile" must show the menu again, and Find Selection, behind its chevron, must open the find navigator in the key row's place on the newest match, "1 of" the count. The navigator's up arrow must go up to the next, and Done must close it, leave that match selected and give the terminal the keyboard back. A drag must scroll back through history and show Latest, whose tap returns to the latest line. Every still must show the terminal, the selection's still the Metal selection and the navigator's still the current match. The simulated Duo's scene doesn't turn with the device, so the app turns its scene when the test asks. It waits up to 150 s for the launch's keyboard, which a loaded Mac has taken 95 s to attach, 12 s for any other, and 30 s for what it checks after a change to hold for half a second.
- `links` presses and taps the web link in the links test with the keyboard down, in the dark appearance. A long press must lift it into a menu with Open Link and Copy Link rather than select a word, and a tap must bring Safari forward within two minutes, since a loaded Mac can take most of one to start it. The test starts with Safari closed, and the app tells the mock server about each link it hands to the system and whether the system accepted it, so a Safari that never comes forward fails as Thrush never handing the link off, the system declining or never answering, or the system accepting it without bringing Safari forward. A failed run keeps what the phone logged about opening links and launching Safari. `PhoneLinkTests.swift` holds every check.

Name a recorded screen instead to capture it alone, with an optional `--appearance light`, `--orientation landscape` and `--keyboard visible` or `hidden`. Add `--layout-only` to save only the settled columns, rows, keyboard and key row measurements a PTY recording needs.

```sh
scripts/test-e2e.sh iphone editor --appearance light --orientation landscape --keyboard visible
```

### Mac

Each Mac test opens the packaged window on your Mac, or on a disposable hosted Mac through the E2E workflow. Run them in a logged-in, unlocked session, since window captures need one.

- `window-lifecycle` runs a shell in a SwiftUI `Window` scene's window. Minimizing the window and restoring it keeps the shell's one socket, and the window draws nothing while minimized, then shows the output the shell wrote meanwhile, as the [lifetime rules](design/lifecycle.md) promise. Then, with a second window open as an app's main window would be, it closes the terminal's window and opens it again, and SwiftUI must show the same window. A wheel scroll must draw the rows it scrolls to, typing must return to the latest and draw it, and the cursor must blink while the window is key, then draw outlined and steady once the other window takes the keyboard. A hosted Mac can keep activation with Finder once the window closes, so the app opens its own bundle when `activate()` doesn't bring it forward.
- `links` points at a web link in the links test, in the dark appearance. Holding ⌘ over it must show the pointing hand, a ⌘-click must open it in the browser, and its right-click menu's Copy Link must copy it. Then ⌘F must give the find bar's field the keyboard to find a word in the prompt, and Esc must close the bar, give the terminal the keyboard back and leave the match selected for ⌘C. `MacLinkTests.swift` holds every check.
- `echo` types a line five times each into Bash, Vim and Codex, over a client's WebSocket to a private `thrush-server`'s PTY, with the same programs `live` needs. Each line starts after a 1.2 s pause, and each key is stamped off the main thread at a random moment in the refresh. The table gives each program's time from the key to the view handing it to the client, to its echo arriving, to the echo's frame and to the display showing it, and the keys macOS gave no display time. The check fails unless, at p95 for every key after the first and for the keys after a pause, the view hands the key on within one refresh and draws the echo's frame within one refresh of it arriving. In Bash and Vim, which echo at once, every key's p95 frame and the p95 frame after a pause must also come within one refresh of the key. The table shows the first key on its own, without gating it. The shell's is the app's first, whose cost in macOS's text input the view prepays, but a cold hosted Mac still takes tens of milliseconds over it. `MacEchoProbe.swift` drives it and `mac/echo.py` judges it.

### Thrush for Mac

Thrush for Mac's UI tests live beside it in `App/Tests/UITests`, and each file runs as `scripts/test-e2e.sh app NAME`, so `WorkspaceTests.swift` is `app workspace`. Each builds with `Support.swift` beside it, which launches the app and runs a command, finds a terminal, waits and keeps a shot the way every test does. Each drives the real app with real keys and clicks, so it runs only on a disposable hosted Mac until agents may drive this one. The runner builds the app with `scripts/build-app.sh app mac` and runs a copy under its own bundle ID, `dev.thrush.desktop.e2e`, so it keeps its own windows and settings. The runner forgets what that copy saved before each test, its windows, settings and sites' data, so every test starts as a first launch does, even after another test on the same Mac. A file of several tests runs each on its own, with a log named for it, such as `accessibility-testSplits.log`. Between them the runner ends any copy a failed test left open and forgets the copy's state, so one failure doesn't fail the tests after it. It points the copy at a thrush-server with an empty folder, which keeps the test off the app's login item, and serves a local page headed "Thrush page" for a web tab to open. The test reads them as `THRUSH_APP`, `THRUSH_SERVER` and `THRUSH_PAGE`. Each test runs on the Mac a person has, and the runner puts this one back as it was afterwards. The hosted image turns on Reduce Transparency and Reduce Motion, so the runner turns both off, and a test that checks either turns it on itself. The image's desktop is solid black, which leaves glass nothing to show, so the runner puts one of macOS's pictures there. The app follows the system's appearance and has none of its own, so `--appearance dark` or `light`, as in `app strip --appearance dark`, puts the Mac itself in Dark or Light through System Events, and `--reduce-transparency` keeps Reduce Transparency on, for a person who has it. The run's log reads back each setting. Each run keeps XCTest's recording of the screen whether the test passes or fails, since that's how the app's motion is judged without a Mac to drive. The update test signs the copy, and the same app a version later, with an identity made for the run, since an app signed ad hoc requires its own hash, and serves a feed whose latest release is the later one. It runs the app's own server, as a person does, so the new version attaches to the server the old one left. CI compiles every Mac UI test on each push with `Tests/E2E/mac/ui-test.py --build-only`, so a test that no longer builds fails there rather than in the next dispatched run. `app accessibility` opens each surface of the chrome, the strip, a web tab, splits, the palette, the location field, find, the notices, the quick terminal, the close sheet, the updater and settings, and runs XCTest's accessibility audit on it, in Dark and Light. The audit misreads text over glass, so the test measures each piece of text it flags in a screenshot, against the background around it, and fails under 4.5:1. What the audit finds that Thrush doesn't draw or name is listed in the test as an exception with its reason.

```sh
gh workflow run e2e.yml --ref BRANCH -f test="app workspace"
gh workflow run e2e.yml --ref BRANCH -f test="app page location strip"
```

Several app tests on one line share a runner and the app's build, one after another, and the job's summary says which passed and which failed. A dispatch replaces an earlier run of the same tests on the same branch, so a fix pushed after a failure doesn't wait behind the stale run.

### Live workflows

`scripts/test-e2e.sh live mac` or `live simulator` takes the shell, Vim and Codex workflows through real programs in the app's window. It needs Homebrew's GNU Bash 5 or later, and its first run fetches the native Codex CLI 0.166.0 and checks it against the release's checksums. The launcher builds the app, starts a private `thrush-server` and removes its shell workspace after the run. On the simulator it first opens the system keyboard in a throwaway prompt, and it deletes its disposable iPhone afterward.

The app's `WorkflowDriver.swift` types and pastes through the same view an app embeds. On Mac that's AppKit's responder and a private pasteboard, and on iPhone the terminal's UIKit text client, the English software keyboard and native rotation, both at the app's normal font and geometry. A loopback relay forwards the original WebSocket messages and hands each output frame to the pinned reference. The controller, `Tests/E2E/live/controller.ts`, holds each step until the app reports a settled layout or acknowledges a checkpoint. Each checkpoint must match the reference's cells and lines at the view's actual grid in a frame the GPU completed, and the client's received and applied byte counts must match what the relay forwarded.

| Workflow | What it checks |
| --- | --- |
| Shell | Correct a mistyped build command, paste its arguments, run units 126 through 130, and copy the exact soft-wrapped path for unit 128 with the native pasteboard. The compiler writes a Mach-O object. |
| Vim | Edit a scratch file, resize or rotate, detach, resume with the same ID, save the exact Unicode text on disk and quit to the original prompt. A resumed attachment keeps its last frame until the replay, so every RGB pixel inside the grid must match before detach and after replay, with the block cursor in the expected cell. |
| Codex | Run the installed CLI, enter the songbird question, follow the streamed answer, navigate both transcript pages and return to Bash with `/quit`. A local Responses provider serves the recorded answer without credentials. Codex must fill its composer with a truecolor background, its blend of the background the view reports with OSC 11. |

It runs shell, Vim and Codex, the happy paths. Name one workflow with `--workflow`, and `--appearance light` for the light palette. On iPhone, each captured checkpoint must show all eight key row controls and three rows of letter keys, and hold the Duo's grid above the keyboard, 45 × 18 in portrait, or 71 × 11 after Vim turns to landscape. Every checkpoint must sit at the latest with the grid showing its screen's rows, and every capture must show the whole grid inside the window and above the key row's glass and shadow, with glyphs to check.

`server.json` records the server source, CLI version and response source, and `source.json` the app build, executable SHA-256, platform and appearance. Each workflow's folder holds its native `workflow-report.json`, the controller's `controller-report.json` and the original captures. If a workflow fails, `controller-at-failure.json` keeps the relay's observations, and if the app had already exited, the folder keeps its crash report and, on the simulator, what the system logged about ending it.

## Before a release

Dispatch the E2E workflow with no input to run every release smoke test, each on its own hosted runner. Each proves a happy path only the platform can show, in the dark appearance, since the renderer and core tests prove each theme. The longest tests, iPhone `interactions` and `links` and the live simulator workflows, ask for runners first, and the Mac tests, which take a third as long, half a minute later. A hosted runner takes a run's tests in the order they asked, so a run waiting on busy runners ends soon after its longest test rather than starting an iPhone test last.

- On iPhone, `interactions` and `links`.
- On Mac, `window-lifecycle` and `links`.
- The live workflows on both platforms, in the dark appearance.

The simulator fails some requests before any of Thrush runs. A hung screenshot gets one more try inside the step, which `Tests/E2E/retries_test.py` checks with stubs on every push, and the job summary names it. Before a phone test, the job deletes the runtimes the hosted Mac registers twice and waits up to three minutes for them to go, since their teardown can otherwise crash its simulator host under a running phone (Apple's 191574717). A phone test that the host still takes down, or a `simctl` call that hung, fails naming it, so rerun that job once. Any other red release run means a Thrush bug.

```sh
gh workflow run e2e.yml
```

The Thrush for Mac workflow builds the app, signs it with the Developer ID in the repository's secrets, notarizes and staples it in `Thrush.dmg`, and keeps the image with its run for the team to install. It publishes nothing. Without the secrets, it signs ad hoc. Every build of the app, `scripts/build-app.sh app mac` included, runs under the hardened runtime with the entitlements in `App/Thrush.entitlements`, and `App/Info.plist` holds the string macOS shows when a program in one of its shells asks for each.

```sh
gh workflow run app.yml
```

## Dogfooding

The agent who changes what a view draws, how it lays out or how it takes input uses the change before asking for review, as [AGENTS.md](../AGENTS.md#shipping-a-change) describes, and attaches what it saw.

Thrush finds its own basic breaks in its own apps, and no app has to find them first. Before each release candidate goes to a person, an agent runs these in the sample app on the Mac and in the iPhone Simulator, and attaches screenshots or a short recording of each:

- Fill history with output, scroll up through it and back, and check that the drawn rows move with the scroller, that Latest shows away from the latest, and that typing returns to it.
- Select across rows and copy, and follow a link.
- Check that the cursor blinks while the view takes typing and turns outlined and steady when it stops, such as when its window or the app loses focus.
- Resize the window or turn the phone, close and reopen the terminal, and restart the server so it starts a new shell. Each time the view rests at the latest and scrolls only through history it has.
- Change the font size and the appearance, and check that the grid and colors follow.

A simulator speaks nothing, and a person judges typing, legibility and feel best on the device. Before each release, a person checks these on a physical iPhone running Toy Box's TestFlight build.

- Run the shell, Vim and Codex workflows in Toy Box, and check that background, dismissal and reconnect keep the client.
- With VoiceOver on, move through a build log line by line and check that it reads each line while the text on screen stays the same. No automated test drives VoiceOver, so this pass is the only check of what it speaks.
- With VoiceOver on, rest its cursor on a terminal line and drop the socket. VoiceOver must say “Reconnecting” once with its cursor still on the line, “New shell” once when the tab returns to a restarted server, with a prompt that accepts input, and “Shell closed” once when the shell exits, then nothing when that client reopens.
- With Full Keyboard Access on, tap the terminal and type a command with spaces, Tab and the arrows on a hardware keyboard. Each must reach the shell rather than move Full Keyboard Access's focus. With VoiceOver on, swipe past the last line to the Terminal text field, double-tap it and type a command.
- Type a command on the English software keyboard. It must reach the shell as typed, without capitals, corrections or smart punctuation. Shaking the phone afterward must offer nothing to undo.
- At the largest Dynamic Type size, with Reduce Motion and Reduce Transparency on, arm Ctrl, choose Shift, check that VoiceOver announces it selected, then use the chord. Check that Latest keeps a readable arrow and label over colored history in both appearances.
- Profile foreground idle and sustained playback for memory and energy, as [the plan](plan.md#performance) describes.
