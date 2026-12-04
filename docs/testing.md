# Testing Thrush

Every check in Thrush belongs to one of five layers. Each layer catches what the ones before it can't reach, so a failure shows up in the cheapest layer that can see it.

| Layer | What it catches | Command | When it runs |
| --- | --- | --- | --- |
| [Unit tests](#unit-tests) | The emulator, conformance with the reference, the session, the renderer and the AppKit and UIKit views | `swift test`, `scripts/test-ios.sh`, `scripts/sync-conformance.sh` | Every push and pull request |
| [Integration tests](#integration-tests) | Apple's WebSocket client against scripted peers, the standalone server with real shells, the WebAssembly package, the browser view against the Mac view and as a page uses it, and the sample built from the public product alone | `scripts/test-integration.sh`, `scripts/test-wasm.sh`, `scripts/test-browsers.sh` | Every push and pull request, and the WebAssembly package's and the browser view's when the core, the renderer or the package changes |
| [End-to-end tests](#end-to-end-tests) | Smoke tests of what only the platform shows: the system keyboard, gestures and turns on iPhone, links handed to the browser, the Mac window's lifetime, VoiceOver on Mac, and Bash, Vim and Codex on real PTYs | `scripts/test-e2e.sh` | Before a release, and on a branch that changes what one covers |
| [Benchmarks](../Benchmarks/README.md) | Core throughput, resize and replay, the comparison with other cores, and drawing and typing in the packaged app | `swift run -c release ThrushBench` | ThrushBench on every push and pull request, the rest on demand |
| [Dogfooding](#dogfooding) | What a person sees using a change, the basics a person does in any terminal, run in the sample apps, and what a person judges best on a device: VoiceOver speech, typing, legibility, memory and energy | The sample app on the Mac and in the iPhone Simulator, Chrome and Safari, then a physical iPhone and Toy Box's TestFlight build | Each view change, and each release candidate |

The layers share `Tests/Fixtures`: recordings of real programs on real PTYs, and the screens the [pinned reference](../Tests/Fixtures/reference/README.md) emulator shows at each of their checkpoints. Expected output always comes from outside Thrush.

Run everything from the repository root with the full Xcode toolchain, `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`. A failing test prints what it expected and what it got.

`scripts/test-browsers.sh`, `scripts/test-ios.sh` and `scripts/test-e2e.sh` each take the whole Mac, so they run one at a time. A second one waits for the first and says so, rather than both starving for cores and timing out. The lock goes with the run that held it, however it ends.

## Unit tests

`swift test` runs four targets on the Mac. The two core targets test the same emulator and differ in who writes the expected state. A person writes it in `ThrushCoreTests`, and the reference writes it in `ThrushConformanceTests`.

- `ThrushCoreTests` writes bytes to the emulator and checks its screen, cursor, modes, history and replies by hand, and how the viewport scrolls, selects and finds links over them. It holds what the reference can't witness, such as Thrush's own keyboard, pasteboard and replay behavior and how often the screen changes. A recording must reach the same state at every checkpoint whether it arrives whole, byte by byte or in its recorded chunks.
- `ThrushConformanceTests` runs every [conformance case](../Tests/Fixtures/reference/conformance/README.md), from each control function to real programs and seeded random streams, through ThrushCore and compares the complete state with the reference's, showing both grids side by side when they differ.
- `ThrushProtocolTests` holds the protocol's decisions as tables. `SessionState`, which every client session runs, and `HostState`, which every server runs, each hear an event and answer with the actions they take. So attach, resume, takeover, reclaim, expiry, held input, retries, resize, catch-up, close and exit are each proved once, for native and browser sessions and both servers.
- `ThrushTests` covers how the native session and its transports carry out those actions over real sockets and app transports, the Metal renderer and the AppKit view.

`scripts/test-ios.sh` runs the UIKit and Metal tests on an iOS 27.2 simulator, the one whose UDID you pass or an iPhone Duo named "Thrush tests" that it creates when needed. It builds the package sources, shader and recordings in an isolated test scheme and keeps the Xcode result under `.build/ios/$udid/Logs/Test`.

`scripts/sync-conformance.sh` checks that the conformance cases still match what the reference produces and that a terminal resumed from Thrush's replay, in ThrushCore and in the reference, shows what the live terminal shows. Then it runs the conformance tests. After a change to the reference or the recordings, `--write` regenerates them. It needs the reference installed once with `bun install --cwd Tests/Fixtures/reference --frozen-lockfile`.

## Integration tests

`scripts/test-integration.sh` runs four parts. Name one or more to run only those.

- `websocket` serves the integration client from Bun. The client uses the URLSession WebSocket transport an app does. One peer plays the first-bytes recording and checks the whole exchange on the wire. Another takes it through ten attachments: fresh shells, detach and return, takeover, reclaim, the idle timeout, in-band replay, recovery, explicit close and exit. Along the way it checks what only the native driver does: a write URLSession can't confirm, keys held through retries and encoded under the modes the replay restores, and a retry the app hides.
- `workflows` plays the recorded [shell, Vim and Codex workflows](../Tests/Fixtures/reference/workflows/README.md) to the client, which must match the reference at every checkpoint.
- `pty` drives the standalone server's [real shells](#real-shells).
- `sample` builds the [sample app](../README.md#try-the-sample-app), a separate package that depends only on the `Thrush` product, for Mac and iPhone Simulator, and links it for iPhone. CI also builds it for Mac with only Command Line Tools, which have neither a Metal compiler nor the SwiftUI macros, as some apps do.

`scripts/test-wasm.sh` builds the WebAssembly package with the swift.org Swift 6.4.2 toolchain and its Wasm SDK. The build fails when what a page loads to show a terminal, the view's module and an entry point's JavaScript, gzips to more than the 162 KB [R9](plan.md#requirements-and-acceptance) allows while the page comes back under its 160 KB goal, on its own or with a session's module. It gzips with pako, zlib written in JavaScript, so a Mac prints the number CI does. Through every program capture, both of its modules must return the same replies as native ThrushCore, the core's module the same replays and the view's the same drawings, byte for byte. The drawings follow each capture, then scroll up through its history in steps that land between rows, and draw it once more unfocused in the light theme. The packed tarball then installs, type-checks and runs under Bun, under Node 22.18 or later and as a Bun-compiled binary, and in each its `TerminalHost` must start, resume, hand over and end shells and catch up a socket that falls behind, over stand-in sockets and programs. Before any of that, the package's TypeScript must be formatted, lint clean and type-check with the Bun that [.bun-version](../.bun-version) pins, which CI installs from npm. [Wasm/build.ts](../Wasm/build.ts) lists what the build needs.

`scripts/test-browsers.sh` compares the browser view with the Mac view, using the module `Wasm/build.ts` wrote. The Mac view draws every program capture at each checkpoint, in the dark and light themes, along with the font faces the Mac drew with. Then Playwright opens Chromium and WebKit, for Chrome and Safari, and each draws the same frames with WebGL2. Playwright's WebKit stands in for Safari, since Playwright can't drive Safari itself. A pixel differs when a channel is more than 48 apart, and no frame may differ on more than 0.5% of its pixels. Then each browser draws the btop, Claude and decorations captures with Menlo, the font apps bring most often, and those frames must differ between the two on under 0.5% too. That tests the view's measuring on a font Core Text never measured. Name browsers to run only those, and pass `--all` to keep every frame. Each frame that differs goes to `.build/browser/<browser>/<other>` as an image of the other frame, the browser's and where they differ, side by side.

Then each browser loads `thrush` from the package and checks its `TerminalView` as a page uses it, with Playwright's keyboard and mouse. These are the browser view's smoke tests. Each proves what the view does with the page's events, and the core's tests prove what the terminal answers. The view must report the grid that fits its element and keep the old grid until the app resizes it, and twice the room must fit twice the cells. Typed text, keys and pastes must send the bytes the xterm and kitty protocols name, and so must the keys an app sends, without taking the focus. Focus changes must send the reports mode 1004 asks for, and an app's theme and the system's must send the reports mode 2031 asks for. A theme must refuse a color the view can't resolve, such as a `var()`. Moving the view to another element must keep its focus and send nothing, and a reset view must look exactly like a new one. A view disposed before it first draws must make no WebGL context, and one whose context is lost as it's made must draw what a new view draws once the browser restores it. A view given `TerminalTheme.dark` must look exactly like one in the system's dark appearance, in all 16 ANSI colors. A view scrolled to the top of its history must look exactly like a new view with those lines, and still after more output. Typing must take it back to the latest, and a view scrolled back to the latest must follow output, with `scrollend` and in a page without it, as in Safari before 26.2. A drag must select what ⌘C copies and a double click a word, and the menu must open over the view's text field with the selection in it, so its Copy copies that. Typing must let go of the selection. In a page that reports a Windows platform, Control-Shift-C and Control-Insert must copy the selection and keep it, Control-Shift-V and Shift-Insert must leave the paste to the browser, and Control-C and Control-V must still reach the program. Holding ⌘ over a link must show the pointing hand. A web link under the mouse must be a link of the page's over just its cells that follows output changing it, and its menu must be the link's. A click must open it only with ⌘, once for a double click and never when the press drags off it, and a middle click must open it. A wheel must scroll history and send nothing. Under mode 1000, a click and a right-click must send SGR reports and cancel the menu, and a middle click on a link must send its report without opening it. A composition must show at the cursor until it ends, and then send its text. In a page with a touch screen, focus must show the key row and fit the grid above it. Its keys must send what a keyboard’s do without taking the focus, Ctrl must arm Control for the next key, and the chooser must arm Option instead. A page too short for a line above the row must keep it away and the whole grid, and focus leaving must clear the latch and give the grid back. A view without the row must fit the grid above the keyboard. The page reports what a strict Content Security Policy would refuse, and the view and its row must put nothing inline that it refuses. A tap on a web link must open it once and send nothing, and leave the focus where it was, and under mode 1000 it must send its reports instead. In Chromium, a page that emulates 3× while it draws at 2× must fit the grid it fits at 2×.

Last, each browser checks the package's `TerminalSession` against a `TerminalHost` that keeps a real Bash. The first page's view must open its socket before it sets up WebGL and first draws, since the session's state exists as it's made. That page opens a file in Vim, which sets application cursor keys, and its socket drops. Up pressed before the replay arrives must reach Vim in application mode once the session resumes. While each waits, a spinner labeled “Reconnecting” must cover the cursor, and go once the session connects. A second page then takes the shell over and presses Up before its replay arrives, which must reach Vim the same way, under a spinner labeled “Connecting”, and the first page must report itself disconnected. A double click on a word in the first page must select it and leave the shell with the second, and a single click must take it back. Closing the first page's session must end the shell. Then a host that keeps one shell turns a second page away while a first holds it. That page must report `full` under a spinner labeled “Connecting”, and connect once the first closes. A session with no ID that closes before it shows must close without opening a socket. These prove the session encodes held keys under the modes the replay restores, against a real shell and the browser's own WebSocket. The protocol's state tests prove every other branch.

### Real shells

The `pty` part starts `ThrushServer` on loopback with a private home and work directory, and removes its data when it finishes. It writes what it measured to `.build/benchmarks/pty-smoke.json`.

- **Numbered logs.** A real shell prints a fresh nonce, then a producer writes 64-byte numbered lines to an 80 × 24 PTY and waits for a second attachment to acknowledge its final screen. One client reads at 1 MiB/s and another takes an 8 MiB burst. A third is stopped while the shell finishes the burst and exits, and resumes a second later. The server must replay its final screen before exit, and the same ID must then start a fresh shell. An independent check reads the markers to locate any loss and compares all 24 rows, live and after reattach.
- **Resizes.** A program paints every row of the alternate screen when asked and ignores SIGWINCH, as many simple programs do. Each resize goes out while the client still holds a frame written for the old grid. The grid shrinks from 80 × 24 to 40 × 12, grows to 60 × 30 and then 100 × 20 before the first answer, and shrinks to 80 × 10. The live terminal must keep its grid until the server's answer arrives, and after each step a fresh attachment's replay must equal the live screen.
- **A session with no ID.** Its shell writes its process ID, and the view hides. The process must be gone within 5 seconds, long before an idle timeout would end it.
- **A full server.** A second server keeps one shell with `--limit 1`. While one client holds it, a second client's session must report `.full` and keep trying, then connect once the first closes its shell.

To use the server with the sample app or your own client, give it an empty data directory and a loopback port. Port zero picks a free one and prints the origin. Control-C stops the server and leaves its data for inspection.

```sh
swift run -c release ThrushServer --port 3129 --data-dir "$(mktemp -d)" --shell /bin/sh
```

## End-to-end tests

ThrushE2E is the internal app that tests Thrush in the [sample app](../README.md#try-the-sample-app)'s own window. It compiles the sample's `ShellWindow.swift` by path, hands its `TerminalView` a package-scoped probe and adds the recorded screens, captures and benchmarks around it. Nothing it adds is public API.

```sh
scripts/build-app.sh e2e mac
scripts/build-app.sh e2e simulator
```

The Mac app is `.build/e2e/mac/Thrush.app`. The iPhone app at `.build/e2e/simulator/Thrush.app` installs as `app.thrush.e2e`. Pass `--endpoint` with the http or ws base URL of a server, and the app hands it to the sample as its `server` default.

`scripts/test-e2e.sh mac|iphone|live TEST` runs one test on your Mac and keeps its captures, checks and logs in `.build/e2e/results/PLATFORM-TEST`. Options after the test go to its runner. The [E2E workflow](../.github/workflows/e2e.yml) runs the same command on a disposable hosted runner and uploads that folder as an artifact. Each test has a limit of about twice its slowest passing run, so a test that hangs fails in its own step, and its job still uploads the folder and shuts down any phone the test left running. A failing test ends its output with the first failure, including the first assertion or compiler error from the log it read, and the folder to look in.

```sh
scripts/test-e2e.sh iphone links
gh workflow run e2e.yml --ref BRANCH -f test="iphone links"
```

The runners live in `Tests/E2E` by platform, and the XCUITest checks in `Tests/E2E/UITests`. When an XCUITest check fails, its folder keeps XCTest's recording of the screen through that test as `TEST-failure.mp4`, named for the test method. When the app stops answering XCTest, such as a launch that never loads accessibility, the folder also keeps XCTest's spindump of it as `TEST-spindump.txt`, which shows whether the app's main thread was busy in Thrush or waiting on the system.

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

Each iPhone test runs on a disposable iPhone Duo with its own mock server. A new phone's first install waits while the phone checks every system bundle in the runtime, which has taken over five minutes on a hosted Mac, so the runner gives it up to ten. If the phone shuts down under a test, `live simulator` included, the runner keeps the last ten minutes of evidence. `simulator-host.log` has what the Mac's simulator service, the tools that called it, the services that mount simulator runtimes and the kernel logged. `simulator-runtimes.log` lists the installed runtimes and where each one is mounted, and `crash-reports` has the run's crash reports. If the Mac's simulator host crashed, which shuts down every booted phone, the test fails saying so and naming its report. A phone test that fails while its phone is still running keeps the run's crash reports too. After a shutdown, the runner boots the phone once more to read its own log, and `simulator-shutdown.log` has what its launchd and any faulting process logged.

If a screenshot hangs past its limit, the runner keeps `screenshot-host-<time>.log` in the test's evidence. `simctl` reads each frame from the phone's render server, SimRenderServer on the Mac, and the log shows whether `simctl` reached the simulator service and whether the render server ever answered it. A busy hosted Mac sometimes leaves the render server hanging, and a hung app can't cause that, since the render server would still return its last frame. So the runner kills a hung screenshot, waits until the Mac answers a cheap simulator request within 5 s, for up to 5 minutes, and takes it once more with a fresh limit. Neither the hang nor that wait counts against the test's waits or a live checkpoint's deadline. A second hang in the same capture, or in the same live checkpoint, fails the test.

XCTest waits up to a minute before and after each action for the animations UIKit started to stop. When `interactions` or `links` sees XCTest wait 20 s, far longer than any animation the app runs, it asks the app for every animation still running in its windows, with each one's view, layer, key, age, repeat count and speed and whether UIKit started it, and keeps the answer as `running-animations-<time>.json`. If XCTest then gives up on the wait, `checks.json`, the job summary and a warning on the run name the action it held up and UIKit's animations that had run longest, or, with none of those in the app's windows, the others that had.

- `interactions` drives the app with XCUITest in the dark appearance. It captures the shell in portrait and landscape, the modifier chooser with keys armed, a full-screen page above the keyboard, the log with the keyboard hidden, shown and turned, and a word selected on the last row under the home indicator, and records the chooser, the keyboard at a prompt, over the page and over the log, selection, history and the turn. Every still must show the terminal, a selection must show the Metal selection, the chooser its armed key and choice, and landscape the shell's checks above the prompt. It raises and hides the keyboard at a prompt on the last row and at one higher up, hides, shows and switches to the emoji keyboard and back over a full-screen program's page, and turns the phone both ways with the keyboard up. Each keyboard change must send one resize with the same columns, and each turn one with new columns and at most one with the same columns on each side of it, before it when UIKit moves the keyboard first and after it when UIKit shows the keyboard again after the turn. The cursor's row must end just above the key row, a prompt higher up must not move, the program's first row must stay at the grid's top and Latest must not show. The simulated Duo's scene doesn't turn with the device, so the app turns its scene when the test asks, and opens the landscape shell already turned. The system's keyboard process has taken 95 s to attach to a new launch on a loaded hosted Mac, showing only the app's key row until then, so the test waits up to 150 s for a launch's keyboard and 12 s for any other, and the job log lists how long each launch's keyboard took. After each keyboard change it waits up to 30 s for what it checks to hold for half a second, since a loaded runner can take seconds to lay the page out again, and what should stay put must hold at every look for 0.75 s.
- `links` taps and presses the links test's links with the keyboard down, in the dark appearance. A tap on a wrapped file name must show an alert titled with its path, with Copy Path and Cancel but no Open, keep the name pressed under the alert and let it go as the alert closes, all without raising the keyboard. A long press on a web link must lift it into a menu with Open Link, Copy Link and Share…, and the wrapped `gh browse` address must act as one link from its last row. A tap on a link must bring Safari forward within two minutes, since a loaded Mac can take most of a minute to start it, while a tap beside it raises the keyboard. The test starts with Safari closed, and the app tells the mock server about each link it hands to the system and whether the system accepted it, so a Safari that never comes forward fails as Thrush never handing the link off, the system declining or never answering, or the system accepting it without bringing Safari forward. A failed run keeps what the phone logged about opening links and launching Safari in `links-system.log`, under the Mac's free disk, and any crash reports in `crash-reports`. `PhoneLinkTests.swift` holds every check.
- `benchmark` runs [the app benchmark](../Benchmarks/app.md), with XCUITest tapping its keys on the software keyboard, and connects a hardware keyboard for the key row's motions alone.

Name a recorded screen instead to capture it alone, with an optional `--appearance light`, `--orientation landscape` and `--keyboard visible` or `hidden`. Add `--layout-only` to save only the settled columns, rows, keyboard and key row measurements a PTY recording needs.

```sh
scripts/test-e2e.sh iphone editor --appearance light --orientation landscape --keyboard visible
```

### Mac

Each Mac test opens the packaged window on your Mac, or on a disposable hosted Mac through the E2E workflow. Run them in a logged-in, unlocked session, since window captures need one.

- `window-lifecycle` covers the window with a second app, minimizes it, then hides the app, each for longer than the server's 30-second idle timeout. Throughout, the same shell must keep one socket and keep parsing its output while the window submits no frames, and the window must show the latest output when it returns, as the [lifetime rules](design/lifecycle.md) promise. Then, with a second app window open as an app's main window would be, it closes the terminal's `Window` scene and opens it again, and SwiftUI must show the same window. A Reset hands the view a new session while the old one is still connected, and the new shell fills history. A wheel scroll must draw the rows it scrolls to, typing must return to the latest and draw it, and the cursor must blink while the window is key, then draw outlined and steady once the other window takes the keyboard. A trackpad scroll under way when the window closes must end with it. Keys typed in the same turn the window shows again, before its session can attach, must reach the shell, and the window opened again behind the other must still draw its shell's output. A hosted Mac can keep activation with Finder once the app hides, so the app opens its own bundle when `activate()` doesn't bring it forward.
- `links` points at the links test's links in the dark appearance. Holding ⌘ over a link must engage it under a pointing hand, including when output clears it and draws it again under the resting pointer, and letting go must restore the pointer. A ⌘-click must open it in the browser, while a plain click or a ⌘-click dragged off it must not. A right-click must put Open Link and Copy Link above Copy, Paste and Select All, with no AutoFill anywhere, and a ⌘-click on a file name must offer only Copy Path. The wrapped `gh browse` address must act as one link from its second row. `MacLinkTests.swift` holds every check.
- `voiceover` has VoiceOver navigate the build log line by line. It must speak `Build complete.` while the displayed text stays unchanged. The test restores the previous VoiceOver setting and keeps the spoken text in `voiceover.log`.
- `benchmark` runs [the app benchmark](../Benchmarks/app.md).

### Live workflows

`scripts/test-e2e.sh live mac` or `live simulator` takes the shell, Vim and Codex workflows through real programs in the app's window. It needs Homebrew's GNU Bash 5 or later, and its first run fetches the native Codex CLI 0.166.0 and checks it against the release's checksums. The launcher builds the app, starts a private `ThrushServer` and removes its shell workspace after the run. On the simulator it first opens the system keyboard in a throwaway prompt, and it deletes its disposable iPhone afterward.

The app's `WorkflowDriver.swift` types and pastes through the same view an app embeds. On Mac that's AppKit's responder and a private pasteboard, and on iPhone the terminal's UIKit text client, the English software keyboard and native rotation, both at the app's normal font and geometry. A loopback relay forwards the original WebSocket messages and hands each output frame to the pinned reference. The controller, `Tests/E2E/live/controller.ts`, holds each step until the app reports a settled layout or acknowledges a checkpoint. Each checkpoint must match the reference's cells and lines at the view's actual grid in a frame the GPU completed, and the session's received and applied byte counts must match what the relay forwarded.

| Workflow | What it checks |
| --- | --- |
| Shell | Correct a mistyped build command, paste its arguments, run units 126 through 130, and copy the exact soft-wrapped path for unit 128 with the native pasteboard. The compiler writes a Mach-O object. |
| Vim | Edit a scratch file, resize or rotate, detach, resume with the same ID, save the exact Unicode text on disk and quit to the original prompt. A resumed attachment keeps its last frame until the replay, so every RGB pixel inside the grid must match before detach and after replay, with the block cursor in the expected cell. |
| Codex | Run the installed CLI, enter the songbird question, follow the streamed answer, navigate both transcript pages and return to Bash with `/quit`. A local Responses provider serves the recorded answer without credentials. |
| Lifecycle | Check the PID and environment after a brief detach. Reclaim a displaced shell by tapping or typing. After the 30-second idle timeout, the same session must accept the replacement shell, keep the previous shell's normal screen in history and discard held input. Capture the replacement prompt, then scroll to capture the previous shell's screen above it. After exit, copy the final output, choose the app's New Shell button in the same view and verify the process ends after an explicit close. |
| Recovery | Suspend the upstream reader through an 8 MiB burst. The same socket repairs the silent tail, and typing a confirmation in the same view reaches the original producer. |

The default runs shell, Vim, Codex and lifecycle. Pass `--workflow recovery` for the backpressure run, or name one workflow, and `--appearance light` for the light palette. On iPhone, each captured checkpoint must show all eight key row controls and three rows of letter keys, and hold the Duo's grid above the keyboard, 45 × 18 in portrait, or 71 × 11 after Vim turns to landscape. Every checkpoint must sit at the latest with the grid showing its screen's rows, and every capture must show the whole grid inside the window and above the key row's glass and shadow, with glyphs to check.

The Codex check records the view's OSC 11 reply, the CLI's truecolor background SGRs and the cell attributes across the editable and submitted user rows. Codex 0.166.0 blends the composer and transcript differently in each appearance, and the expected RGB values come from the CLI's pinned style definitions. [Composer](https://github.com/openai/codex/blob/rust-v0.166.0/codex-rs/tui/src/style.rs#L261) · [Submitted message](https://github.com/openai/codex/blob/rust-v0.166.0/codex-rs/tui/src/style.rs#L68)

`server.json` records the server source, CLI version and response source, and `source.json` the app build, executable SHA-256, platform and appearance. Each workflow's folder holds its native `workflow-report.json`, the controller's `controller-report.json` and the original captures. Pass `--trace-lifecycle-frames` for a frame-level record of the lifecycle workflow. The relay then records the attachment, ordinal and payload of each message, and the app records what URLSession returned, which bytes the terminal received and applied, and each input and control write in `native-wire.jsonl`. If a workflow fails, `controller-at-failure.json` keeps the relay's observations, and if the app had already exited, the folder keeps its crash report and, on the simulator, what the system logged about ending it.

## Before a release

Dispatch the E2E workflow with no input to run every release smoke test, each on its own hosted runner. Each proves a happy path only the platform can show, in the dark appearance, since the renderer and core tests prove each theme. The longest tests, iPhone `interactions` and `links` and the live simulator workflows, ask for runners first. The other iPhone tests ask half a minute later and the Mac tests, which take a third as long, half a minute after that. A hosted runner takes a run's tests in the order they asked, so a run waiting on busy runners ends soon after its longest test rather than starting an iPhone test last.

- On iPhone, `interactions`, `links` and `benchmark`.
- On Mac, `window-lifecycle`, `links`, `voiceover` and `benchmark`.
- The live workflows on both platforms, in the dark appearance.

The simulator fails some requests before any of Thrush runs. When it fails to install the app, to launch it ("does not have a process ID" or "Failed to terminate"), to connect the hardware keyboard, to send the app to the background or to take a screenshot before its limit, or when xcodebuild can't find the booted phone to start a UI test runner, the runner tries once more inside the step. A live run whose app times out asking its controller, a process on the same Mac, for the workflow's state runs that workflow once more, and a live failure's first line gives the controller's error beside the app's. A hung screenshot, a runner that can't find its phone and a live run whose driver lost its controller all wait for the Mac to answer before their retry, and the retry says how long that took. A Mac that doesn't answer for 5 minutes fails the test with a message saying so. These retries almost never run on a hosted Mac, so `Tests/E2E/retries_test.py` checks them with stubs and no simulator, including that each still fails a Thrush failure the first time, and CI runs it on every push. The job summary, a warning on the run and the test's `checks.json` name every retry, and a screenshot's retry says when it hung. Any other failure, including a Thrush check that fails on a loaded runner, fails the job the first time. The benchmarks run with `--record-timing`, which records a timing a hosted runner misses instead of failing, and the job summary opens with a table of every timing that missed its local budget. A hosted Mac registers its watchOS and tvOS 27.0 runtimes twice and tears the copies down minutes into a job, which can crash its simulator host under a running phone (Apple's 191574717). So before a phone test, the job deletes the copies and waits the half minute the Mac takes to finish. When the Mac's simulator host still crashes, shuts a phone test's phone down and leaves its crash report, and every failure the test recorded came after the crash, `scripts/test-e2e.sh` waits for the Mac to answer and runs the test once more on a fresh phone. It keeps the first attempt in `first-attempt`, names the retry the same way, and the job summary lists how the first attempt failed. A failure before the crash is Thrush's and fails the job. A phone that goes down with no such report still fails. So a red release run means a Thrush bug, and one green run is enough. The exception is any other `simctl` call that hung past its limit, which the job's failure names, and that gets one rerun.

```sh
gh workflow run e2e.yml
```

## Dogfooding

The agent who changes what a view draws, how it lays out or how it takes input uses the change before asking for review, as [AGENTS.md](../AGENTS.md#shipping-a-change) describes, and attaches what it saw.

Thrush finds its own basic breaks in its own apps, and no app has to find them first. Before each release candidate goes to a person, an agent runs these in the sample app on the Mac and in the iPhone Simulator, and attaches screenshots or a short recording of each:

- Fill history with output, scroll up through it and back, and check that the drawn rows move with the scroller, that Latest shows away from the latest, and that typing returns to it.
- Select across rows and copy, and follow a link.
- Check that the cursor blinks while the view takes typing and turns outlined and steady when it stops, such as when its window or the app loses focus.
- Resize the window or turn the phone, close and reopen the terminal, and let the server replace an expired shell. Each time the view rests at the latest and scrolls only through history it has.
- Change the font size and the appearance, and check that the grid and colors follow.

A simulator speaks nothing, and a person judges typing, legibility and feel best on the device. Before each release, a person checks these on a physical iPhone running Toy Box's TestFlight build.

- Run the shell, Vim and Codex workflows in Toy Box, and check that background, dismissal and reconnect keep the session.
- With VoiceOver on, rest its cursor on a terminal line and drop the socket. VoiceOver must say “Reconnecting” once with its cursor still on the line, “New shell” once when you return to the tab after the idle timeout ends its shell, with a prompt that accepts input, and “Shell closed” once when the shell exits, then nothing when that session reopens.
- Type a command on the English software keyboard. It must reach the shell as typed, without capitals, corrections or smart punctuation. Shaking the phone afterward must offer nothing to undo.
- At the largest Dynamic Type size, with Reduce Motion and Reduce Transparency on, run the checks in [the glass design](design/glass.md#checking-a-running-app).
- Profile foreground idle and sustained playback for memory and energy, as [the plan](plan.md#performance) describes.
