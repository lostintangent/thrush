#if os(macOS)
import AppKit
import QuartzCore
import Thrush

/// Opt-in check inside the normal packaged terminal window, with no visibility or input overrides. A shell runs in a
/// `Window` scene's window, which the runner captures before anything scrolls, to check that the canvas shows under
/// its toolbar. Minimizing the window and restoring it keeps the shell's socket and shows the output it
/// wrote meanwhile. Closing the window and opening it again shows the same window, where a scroll draws the rows it
/// shows, typing returns to the latest, and the cursor blinks while the window is key and is outlined once it isn't.
@MainActor
final class MacWindowLifecycleProbe {
    private struct Marker { let pid, tick: Int }
    /// What the shell wrote and the window drew while it was minimized.
    private struct Minimized: Encodable {
        let shellPID, firstTick, finalTick, framesWhileMinimized: Int
    }
    /// What the view drew after the window closed and opened again.
    private struct Reopen: Encodable {
        let sameWindow: Bool
        let scrolledRows, framesAfterScroll, framesAfterTyping, blinkFrames, outlineFrames, framesWhileOutlined: Int
        let latestGridTop, scrolledGridTop: Double
    }
    private struct Report: Encodable {
        let socketAttempts, readyEvents: Int
        let minimized: Minimized
        let reopen: Reopen
    }
    /// What the view showed in its latest submitted frame.
    private struct Drawn { let offset: Int, focused: Bool, gridTop: Double }
    /// The window the runner captures, in points.
    private struct Titlebar: Encodable {
        let pid: Int32
        let windowWidth, titlebarHeight: Double
    }

    private let host: E2EHost
    private let window: NSWindow
    /// Where the report goes, beside the files the probe and the runner hand each other.
    private let folder: URL
    private var readyEvents = 0
    private var submitted = 0
    private var inFlight: [Double: UInt64] = [:]
    private var lastCompleted: UInt64?
    private var drawn: Drawn?

    private init(_ host: E2EHost, _ window: NSWindow, folder: URL) {
        self.host = host
        self.window = window
        self.folder = folder
    }

    static func startIfRequested(host: E2EHost, window: NSWindow) {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--window-lifecycle"), index + 1 < arguments.count else { return }
        let destination = URL(fileURLWithPath: arguments[index + 1])
        let check = Self(host, window, folder: destination.deletingLastPathComponent())
        check.observe()
        Task {
            do {
                let report = try await check.run()
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(report).write(to: destination, options: .atomic)
                NSApp.terminate(nil)
            } catch {
                FileHandle.standardError.write(Data("Window lifecycle check failed: \(error)\n".utf8))
                exit(EXIT_FAILURE)
            }
        }
    }

    private func observe() {
        host.onReady = { [weak self] _ in self?.readyEvents += 1 }
        host.view.onFrameSubmitted = { [weak self] time, _, grid in
            guard let self else { return }
            submitted += 1
            drawn = Drawn(offset: host.view.viewport.offset, focused: host.view.drawsFocused, gridTop: grid.minY)
            if let generation = host.view.viewport.terminal?.generation { inFlight[time] = generation }
        }
        host.view.onFrameCompleted = { [weak self] frame in
            guard let self, let generation = inFlight.removeValue(forKey: frame.submittedAt), frame.gpuCompleted else { return }
            lastCompleted = max(lastCompleted ?? 0, generation)
        }
    }

    private var frontmost: String? { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    private var visible: Bool { window.isVisible && !window.isMiniaturized && !NSApp.isHidden }

    /// Waits for `predicate`, failing only once a minute passes, as a hang.
    private func wait(_ description: String, until predicate: () async -> Bool) async throws {
        let deadline = CACurrentMediaTime() + 60
        while !(await predicate()) {
            guard CACurrentMediaTime() < deadline else {
                throw Failure("\(description); frontmost=\(frontmost ?? "none"), windowVisible=\(visible), windowKey=\(window.isKeyWindow), ready=\(readyEvents), submitted=\(submitted), nativeGeneration=\(String(describing: host.view.viewport.terminal?.generation)), completedGeneration=\(String(describing: lastCompleted)), offset=\(host.view.viewport.offset), drawnOffset=\(String(describing: drawn?.offset)), focused=\(host.view.drawsFocused).")
            }
            try await Task.sleep(for: .milliseconds(60))
        }
    }

    private func run() async throws -> Report {
        guard let client = host.client else { throw Failure("Missing terminal client.") }
        let actor = client.actor
        try await wait("The terminal must have a usable shell") { readyEvents == 1 && visible }
        // A new window gives its terminal the keyboard before anyone clicks it.
        try await wait("The new window must give the terminal the keyboard") {
            (window.firstResponder as? NSView)?.isDescendant(of: host.view) == true
        }
        // The terminal itself must be a tty, and the shell supplies its own PID and a tick each second.
        let command = #"if test -t 0; then i=0; while test "$i" -lt 12; do printf 'thrush-tick %s %s\n' "$$" "$i"; i=$((i+1)); sleep 1; done; fi"#
        try NativeWorkflowActions.input(.text(command + "\r"), view: host.view)
        try await wait("The window must draw the shell's first tick") {
            guard let shown = host.view.viewport.terminal, marker(in: shown) != nil else { return false }
            return (lastCompleted ?? 0) >= shown.generation
        }
        try await captureBeforeScrolling()
        let minimized = try await minimize(actor: actor)
        // Minimizing keeps the shell's one socket. Reopening the window later attaches it again.
        let attempts = await actor.socketAttempts, ready = readyEvents
        guard attempts == 1, ready == 1 else {
            throw Failure("Expected one socket and one ready, observed \(attempts) and \(ready).")
        }
        try await wait("The shell's ticks must finish") { marker(in: host.view.viewport.terminal)?.tick == 11 }
        host.keepsRunningWithoutWindows = true
        let reopened = try await reopen()
        await host.client?.close()
        return Report(socketAttempts: attempts, readyEvents: ready, minimized: minimized, reopen: reopened)
    }

    /// Asks the runner to capture the window before anything has scrolled, and waits for the capture. The sample's
    /// canvas runs under its toolbar, so the runner checks that the canvas shows there, rather than a title bar macOS
    /// draws over it.
    private func captureBeforeScrolling() async throws {
        let request = folder.appending(path: "titlebar.json"), capture = folder.appending(path: "titlebar.png")
        let titlebar = Titlebar(pid: getpid(), windowWidth: window.frame.width,
                                titlebarHeight: window.frame.height - window.contentLayoutRect.maxY)
        try JSONEncoder().encode(titlebar).write(to: request, options: .atomic)
        try await wait("The runner must capture the window") { FileManager.default.fileExists(atPath: capture.path) }
        progress("The runner captured the window before anything scrolled.")
    }

    /// Minimizes the window while the shell writes, then restores it. The window draws nothing while minimized, and
    /// once restored it draws what the shell wrote.
    private func minimize(actor: ClientActor) async throws -> Minimized {
        window.performMiniaturize(nil)
        try await wait("The window must minimize") { window.isMiniaturized }
        let before = submitted
        guard let first = marker(in: await actor.snapshot()) else { throw Failure("Missing the shell's tick.") }
        try await wait("The shell must keep writing while the window is minimized") {
            (marker(in: await actor.snapshot())?.tick ?? 0) >= first.tick + 3
        }
        let parsed = await actor.snapshot()
        guard let final = marker(in: parsed), final.pid == first.pid else { throw Failure("The shell changed.") }
        let framesWhileMinimized = submitted - before
        window.deminiaturize(nil)
        try await takeKeyboard()
        try await wait("The restored window must draw what the shell wrote while it was minimized") {
            visible && (lastCompleted ?? 0) >= parsed.generation
        }
        progress("The window minimized and restored with the shell's latest output.")
        return Minimized(shellPID: final.pid, firstTick: first.tick, finalTick: final.tick,
                         framesWhileMinimized: framesWhileMinimized)
    }

    /// Closes the window and opens it again, as an app's terminal window does beside its main window. Then scrolling,
    /// typing, the cursor's blink and its outline must each draw. A view that only draws new output, or that waits
    /// for the window to display it, fails here.
    private func reopen() async throws -> Reopen {
        // The app's main window stays open, so closing the terminal's leaves the app active.
        let other = NSWindow(contentRect: NSRect(x: window.frame.maxX + 20, y: window.frame.minY, width: 240, height: 120),
                             styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.title = "Other"
        defer { other.close() }
        try await takeKeyboard()
        other.orderFront(nil)
        guard let input = host.view.subviews.first(where: { $0 is NSTextInputClient }) else {
            throw Failure("The view had no input.")
        }

        window.performClose(nil)
        try await wait("The window must close") { !window.isVisible }
        guard let openWindow = host.openWindow else { throw Failure("The window scene had no way to open again.") }
        openWindow()
        try await takeKeyboard()
        // A window scene shows the window it kept, which no longer passes needsDisplay on to its views.
        guard host.view.window === window else { throw Failure("SwiftUI opened a new window instead of the one it kept.") }
        try await wait("The reopened window's shell must answer") { host.hasUsableClient }
        progress("The window closed and opened again.")

        // The shell fills history.
        try NativeWorkflowActions.input(.text("i=0; while [ $i -lt 90 ]; do echo fill-$i; i=$((i+1)); done\r"), view: host.view)
        try await wait("The shell's output must fill history and draw") {
            guard let shown = host.view.viewport.terminal, shown.rows.contains(where: { $0.text == "fill-89" }) else { return false }
            return (lastCompleted ?? 0) >= shown.generation
        }
        try await settle()
        guard let latestTop = drawn?.gridTop else { throw Failure("The view drew no frame of its history.") }

        // A wheel scrolls up through history, and the view draws the rows it scrolled to.
        guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 10, wheel2: 0, wheel3: 0),
              let event = NSEvent(cgEvent: wheel) else { throw Failure("The view took no wheel.") }
        let beforeScroll = submitted
        input.scrollWheel(with: event)
        try await wait("A scroll into history must draw the rows it shows") {
            host.view.viewport.offset > 0 && submitted > beforeScroll && drawn?.offset == host.view.viewport.offset
        }
        let scrolled = host.view.viewport.offset
        let framesAfterScroll = submitted - beforeScroll
        let scrolledTop = drawn?.gridTop ?? latestTop
        progress("A scroll into history drew the rows it showed.")

        // Typing returns to the latest.
        let beforeTyping = submitted
        try NativeWorkflowActions.input(.text("true\r"), view: host.view)
        try await wait("Typing must return the view to the latest and draw it") {
            host.view.viewport.offset == 0 && submitted > beforeTyping && drawn?.offset == 0
        }
        let framesAfterTyping = submitted - beforeTyping
        progress("Typing returned to the latest and drew it.")
        try await settle()

        // The cursor blinks while the window takes typing, drawing frames with no output. The app holds it still for
        // the other checks' frame counts.
        host.view.prefersNonBlinkingCursor = false
        defer { host.view.prefersNonBlinkingCursor = true }
        try await takeKeyboard()
        try await wait("The window must take typing") { host.view.drawsFocused }
        try await Task.sleep(for: .milliseconds(300))
        let beforeBlink = submitted
        try await wait("The cursor must blink in the key window") { submitted - beforeBlink >= 3 }
        let blinkFrames = submitted - beforeBlink
        progress("The cursor blinked in the key window.")

        // The other window taking the keyboard leaves the cursor outlined and steady.
        let beforeOutline = submitted
        other.makeKeyAndOrderFront(nil)
        try await wait("The cursor must draw outlined once its window loses the keyboard") {
            !window.isKeyWindow && !host.view.drawsFocused && submitted > beforeOutline && drawn?.focused == false
        }
        let outlineFrames = submitted - beforeOutline
        try await Task.sleep(for: .milliseconds(300))
        let beforeSteady = submitted
        try await Task.sleep(for: .seconds(1.5))
        let framesWhileOutlined = submitted - beforeSteady
        guard framesWhileOutlined == 0 else {
            throw Failure("The outlined cursor drew \(framesWhileOutlined) frames in 1.5 s with no output, so it kept blinking.")
        }
        progress("The cursor drew outlined and steady once its window lost the keyboard.")
        window.makeKeyAndOrderFront(nil)
        return Reopen(sameWindow: true, scrolledRows: scrolled,
                      framesAfterScroll: framesAfterScroll, framesAfterTyping: framesAfterTyping, blinkFrames: blinkFrames,
                      outlineFrames: outlineFrames, framesWhileOutlined: framesWhileOutlined,
                      latestGridTop: latestTop, scrolledGridTop: scrolledTop)
    }

    private func progress(_ step: String) {
        FileHandle.standardError.write(Data("Window lifecycle: \(step)\n".utf8))
    }

    /// Brings the app forward with the terminal's window key. A hosted Mac can hand activation to Finder after the
    /// app closes or minimizes its window and refuse it back to `activate()`, so the app then opens its own bundle,
    /// which Launch Services brings forward as it does any app it opens.
    private func takeKeyboard() async throws {
        let deadline = CACurrentMediaTime() + 60
        var reopened = false
        while !(window.isVisible && window.isKeyWindow && NSApp.isActive && host.view.window != nil) {
            guard CACurrentMediaTime() < deadline else {
                throw Failure("The window must open and take the keyboard; frontmost=\(frontmost ?? "none"), "
                              + "active=\(NSApp.isActive), visible=\(window.isVisible), key=\(window.isKeyWindow).")
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            if !reopened, CACurrentMediaTime() > deadline - 58, !NSApp.isActive {
                reopened = true
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                _ = try? await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Waits until the view's terminal has held still for a second.
    private func settle() async throws {
        var last = host.view.viewport.terminal?.generation, since = CACurrentMediaTime()
        try await wait("The shell's output must settle") {
            let now = host.view.viewport.terminal?.generation
            if now != last { (last, since) = (now, CACurrentMediaTime()) }
            return CACurrentMediaTime() - since >= 1
        }
    }

    private func marker(in terminal: Terminal?) -> Marker? {
        guard let terminal else { return nil }
        for row in terminal.rows.reversed() {
            let fields = row.text.split(separator: " ")
            if fields.count == 3, fields[0] == "thrush-tick", let pid = Int(fields[1]), let tick = Int(fields[2]) {
                return Marker(pid: pid, tick: tick)
            }
        }
        return nil
    }
}
#endif
