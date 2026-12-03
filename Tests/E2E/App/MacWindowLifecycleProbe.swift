#if os(macOS)
import AppKit
import QuartzCore
import Thrush

/// Opt-in test running inside the normal packaged terminal view. No visibility or input overrides.
@MainActor
final class MacWindowLifecycleProbe {
    private enum Phase: String, CaseIterable { case covered, minimized, hidden }
    private struct Marker { let pid, tick: Int }
    private struct Interval: Encodable {
        let phase: String
        let durationSeconds: Double
        let shellPID, firstTick, finalTick, hiddenSubmissions: Int
        let hiddenGeneration, revealedGeneration: UInt64
        let frontmostBundle: String?
    }
    /// What the view drew after the window closed and opened again and its shell reset.
    private struct Reopen: Encodable {
        let sameWindow: Bool
        let scrolledRows, framesAfterScroll, framesAfterTyping, blinkFrames, outlineFrames, framesWhileOutlined: Int
        let latestGridTop, scrolledGridTop: Double
        let typedWhileAttaching: Bool
    }
    private struct Report: Encodable {
        let socketAttempts, readyEvents: Int
        let intervals: [Interval]
        let reopen: Reopen
    }
    /// What the view showed in its latest submitted frame.
    private struct Drawn { let offset: Int, focused: Bool, gridTop: Double }

    private let host: E2EHost
    private let window: NSWindow
    private let coverURL: URL
    private let coverID = "app.thrush.lifecycle-cover"
    private var cover: NSRunningApplication?
    private var phase: Phase?
    private var hiddenSubmissions = 0
    private var readyEvents = 0
    private var submitted = 0
    private var completed = 0
    private var inFlight: [Double: UInt64] = [:]
    private var lastCompleted: UInt64?
    private var drawn: Drawn?

    private init(_ host: E2EHost, _ window: NSWindow, _ coverURL: URL) {
        self.host = host
        self.window = window
        self.coverURL = coverURL
    }

    static func startIfRequested(host: E2EHost, window: NSWindow) {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--window-lifecycle"), index + 2 < arguments.count else { return }
        let destination = URL(fileURLWithPath: arguments[index + 1])
        let check = Self(host, window, URL(fileURLWithPath: arguments[index + 2]))
        check.observe()
        Task {
            do {
                let report = try await check.run()
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(report).write(to: destination, options: .atomic)
                NSApp.terminate(nil)
            } catch {
                check.cover?.terminate()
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
            if let generation = host.view.snapshot?.generation { inFlight[time] = generation }
            if let phase, isObscured(phase) { hiddenSubmissions += 1 }
        }
        host.view.onFrameCompleted = { [weak self] frame in
            guard let self, let generation = inFlight.removeValue(forKey: frame.submittedAt), frame.gpuCompleted else { return }
            completed += 1
            lastCompleted = max(lastCompleted ?? 0, generation)
        }
    }

    private var frontmost: String? { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    private var visible: Bool {
        window.isVisible && window.occlusionState.contains(.visible) && !window.isMiniaturized && !NSApp.isHidden
    }

    private func isObscured(_ phase: Phase) -> Bool {
        switch phase {
        case .covered: !window.occlusionState.contains(.visible) && frontmost == coverID && !window.isMiniaturized && !NSApp.isHidden
        case .minimized: window.isMiniaturized
        case .hidden: NSApp.isHidden
        }
    }

    private func wait(_ description: String, timeout: Double = 12, until predicate: () async -> Bool) async throws {
        let deadline = CACurrentMediaTime() + timeout
        while !(await predicate()) {
            guard CACurrentMediaTime() < deadline else {
                throw Failure("\(description); frontmost=\(frontmost ?? "none"), windowVisible=\(visible), windowKey=\(window.isKeyWindow), ready=\(readyEvents), submitted=\(submitted), completed=\(completed), nativeGeneration=\(String(describing: host.view.snapshot?.generation)), completedGeneration=\(String(describing: lastCompleted)), offset=\(host.view.viewport.offset), drawnOffset=\(String(describing: drawn?.offset)), focused=\(host.view.drawsFocused).")
            }
            try await Task.sleep(for: .milliseconds(60))
        }
    }

    private func run() async throws -> Report {
        guard let terminalSession = host.session else { throw Failure("Missing terminal session.") }
        let actor = terminalSession.actor
        try await wait("The uncovered terminal must have a usable shell", timeout: 25) { readyEvents == 1 && visible }
        // The terminal itself must be a tty, and the shell supplies its own PID and monotonic tick.
        let command = #"if test -t 0; then i=0; while test "$i" -lt 145; do printf 'thrush-cover %s %s\n' "$$" "$i"; i=$((i+1)); sleep 1; done; fi"#
        try NativeWorkflowActions.input(.text(command + "\r"), view: host.view)
        try await wait("The real shell must write its PID into the emulator") { self.marker(in: await actor.snapshot()) != nil }
        try await wait("The uncovered terminal must render its first shell marker", timeout: 25) {
            guard let snapshot = self.host.view.snapshot, self.marker(in: snapshot) != nil,
                  let completed = self.lastCompleted else { return false }
            return self.visible && completed >= snapshot.generation
        }
        var intervals: [Interval] = []
        for step in Phase.allCases { intervals.append(try await measure(step, actor: actor)) }
        let attempts = await actor.socketAttempts
        guard attempts == 1, readyEvents == 1 else {
            throw Failure("Expected one socket and one ready, observed \(attempts) and \(readyEvents).")
        }
        let ready = readyEvents
        host.keepsRunningWithoutWindows = true
        let reopened = try await reopen()
        try await host.session?.close()
        return Report(socketAttempts: attempts, readyEvents: ready, intervals: intervals, reopen: reopened)
    }

    /// Closes the window and opens it again, as an app's terminal window does beside its main window, and resets its
    /// shell. Then scrolling, typing, the cursor's blink and its outline must each draw, a scroll under way when the
    /// window closed must not outlast it, keys typed as the window opens again must reach the shell, and a window
    /// opened behind another must still show its shell's output. A view that only draws new output fails here, as
    /// MetalKit's did after a reopen.
    private func reopen() async throws -> Reopen {
        // The app's main window stays open, so closing the terminal's leaves the app active.
        let other = NSWindow(contentRect: NSRect(x: window.frame.maxX + 20, y: window.frame.minY, width: 240, height: 120),
                             styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.title = "Other"
        defer { other.close() }
        try await takeKeyboard()
        other.orderFront(nil)
        try await wait("The shell's ticks must finish", timeout: 60) { marker(in: host.view.snapshot)?.tick == 144 }
        try await settle()
        guard let input = host.view.subviews.first(where: { $0 is NSTextInputClient }) else {
            throw Failure("The view had no input.")
        }

        // The window closes and opens again.
        try await close()
        try await open(focused: true)
        // A window scene shows the window it kept, which is what leaves MetalKit's redraw switched off.
        guard host.view.window === window else { throw Failure("SwiftUI opened a new window instead of the one it kept.") }
        progress("The window closed and opened again.")

        // A Reset hands the same view a new session while the old one is still connected, then closes the old.
        let readyBefore = readyEvents
        let previous = host.resettableShell.reset()
        try await wait("The view must show the reset shell at the latest", timeout: 25) {
            host.session !== previous && host.hasUsableSession && readyEvents > readyBefore
                && host.view.viewport.offset == 0 && !host.view.viewport.isScrolling
        }
        // The old session detached when the window closed, so there may be nothing left to tell the server.
        try? await previous.close()
        progress("The reset shell showed at the latest.")

        // A real shell fills history.
        try NativeWorkflowActions.input(.text("i=0; while [ $i -lt 90 ]; do echo fill-$i; i=$((i+1)); done\r"), view: host.view)
        try await wait("The shell's output must fill history and draw", timeout: 25) {
            guard let snapshot = host.view.snapshot, snapshot.rows.contains(where: { $0.text == "fill-89" }) else { return false }
            return (lastCompleted ?? 0) >= snapshot.generation
        }
        try await settle()
        guard let latestTop = drawn?.gridTop else { throw Failure("The view drew no frame of its history.") }

        // A wheel scrolls up through history, and the view draws the rows it scrolled to.
        guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 10, wheel2: 0, wheel3: 0),
              let event = NSEvent(cgEvent: wheel) else { throw Failure("The view took no wheel.") }
        let beforeScroll = submitted
        input.scrollWheel(with: event)
        try await wait("A scroll into history must draw the rows it shows", timeout: 5) {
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

        // The cursor blinks while the window takes typing. The app holds it still for the other checks' frame counts.
        host.view.prefersNonBlinkingCursor = false
        defer { host.view.prefersNonBlinkingCursor = true }
        try await takeKeyboard()
        try await wait("The window must take typing") { host.view.drawsFocused }
        try await Task.sleep(for: .milliseconds(300))
        let beforeBlink = submitted
        try await Task.sleep(for: .seconds(2.2))
        let blinkFrames = submitted - beforeBlink
        guard blinkFrames >= 3 else {
            throw Failure("The cursor drew \(blinkFrames) frames in 2.2 s of a key window with no output, so it didn't blink.")
        }
        progress("The cursor blinked in the key window.")

        // The other window taking the keyboard leaves the cursor outlined and steady.
        let beforeOutline = submitted
        other.makeKeyAndOrderFront(nil)
        try await wait("The cursor must draw outlined once its window loses the keyboard", timeout: 5) {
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

        // A trackpad scroll is under way at the latest when the window closes. It ends with the window.
        try swipe(0, phase: .began, input: input)
        try swipe(-40, phase: .changed, input: input)
        try await wait("A trackpad scroll must be under way at the latest") {
            host.view.viewport.isScrolling && host.view.viewport.offset == 0
        }
        try await close()
        try await open(focused: true)
        try await wait("The scroll under way when the window closed must end with it", timeout: 5) {
            !host.view.viewport.isScrolling && host.view.viewport.offset == 0
        }
        progress("A scroll under way when the window closed ended with it.")

        // Keys typed the moment the window shows again wait for its session to attach, then reach the shell. Showing
        // the window starts the view in this same turn, so the keys arrive before the session can attach.
        try await close()
        window.makeKeyAndOrderFront(nil)
        let typedWhileAttaching = host.session?.status != .connected
        guard host.view.focusInput() else {
            throw Failure("The window that opened again took no typing until its session attached, so it dropped keys.")
        }
        try NativeWorkflowActions.input(.text("sleep 4; echo after-reopen\r"), view: host.view)
        try await wait("The shell must echo what the window typed as it opened again", timeout: 10) {
            host.view.snapshot?.rows.contains { $0.text.hasSuffix("sleep 4; echo after-reopen") } == true
        }
        progress("Keys typed as the window opened again reached the shell.")

        // A window that opens again behind another still shows its shell's output.
        try await close()
        try await open(focused: false)
        try await wait("Output must draw in a window opened again behind another", timeout: 15) {
            guard !window.isKeyWindow, let snapshot = host.view.snapshot,
                  snapshot.rows.contains(where: { $0.text == "after-reopen" }) else { return false }
            return (lastCompleted ?? 0) >= snapshot.generation
        }
        progress("Output drew in a window opened again behind another.")
        window.makeKeyAndOrderFront(nil)
        return Reopen(sameWindow: true, scrolledRows: scrolled,
                      framesAfterScroll: framesAfterScroll, framesAfterTyping: framesAfterTyping, blinkFrames: blinkFrames,
                      outlineFrames: outlineFrames, framesWhileOutlined: framesWhileOutlined,
                      latestGridTop: latestTop, scrolledGridTop: scrolledTop,
                      typedWhileAttaching: typedWhileAttaching)
    }

    private func progress(_ step: String) {
        FileHandle.standardError.write(Data("Window lifecycle: \(step)\n".utf8))
    }

    /// Closes the terminal's window as its close button does.
    private func close() async throws {
        window.performClose(nil)
        try await wait("The window must close") { !window.isVisible }
        try await Task.sleep(for: .seconds(1))
    }

    /// Opens the window scene again, taking the keyboard as an app's does, or behind the window that has it.
    private func open(focused: Bool) async throws {
        if focused {
            guard let openWindow = host.openWindow else { throw Failure("The window scene had no way to open again.") }
            openWindow()
            try await takeKeyboard()
        } else {
            window.orderFront(nil)
            try await wait("The window must open again behind the one that has the keyboard") {
                window.isVisible && !window.isKeyWindow && host.view.window != nil
            }
        }
    }

    /// Brings the app forward with the terminal's window key. A hosted Mac can hand activation to Finder after the
    /// app hides or closes its window and refuse it back to `activate()`, so the app then opens its own bundle, which
    /// Launch Services brings forward as it does any app it opens.
    private func takeKeyboard() async throws {
        let deadline = CACurrentMediaTime() + 20
        var reopened = false
        while !(window.isVisible && window.isKeyWindow && NSApp.isActive && host.view.window != nil) {
            guard CACurrentMediaTime() < deadline else {
                throw Failure("The window must open and take the keyboard; frontmost=\(frontmost ?? "none"), "
                              + "active=\(NSApp.isActive), visible=\(window.isVisible), key=\(window.isKeyWindow).")
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            if !reopened, CACurrentMediaTime() > deadline - 18, !NSApp.isActive {
                reopened = true
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                _ = try? await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// A trackpad event that travels `points` toward history, or toward the latest when negative, in a phase of its
    /// gesture.
    private func swipe(_ points: Int32, phase: NSEvent.Phase, input: NSView) throws {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: points,
                                  wheel2: 0, wheel3: 0) else { throw Failure("The view took no trackpad scroll.") }
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        guard let scroll = NSEvent(cgEvent: event) else { throw Failure("The view took no trackpad scroll.") }
        input.scrollWheel(with: scroll)
    }

    /// Waits until the view's terminal has held still for a second.
    private func settle() async throws {
        var last = host.view.snapshot?.generation, since = CACurrentMediaTime()
        try await wait("The shell's output must settle") {
            let now = host.view.snapshot?.generation
            if now != last { (last, since) = (now, CACurrentMediaTime()) }
            return CACurrentMediaTime() - since >= 1
        }
    }

    private func measure(_ step: Phase, actor: SessionActor) async throws -> Interval {
        phase = step
        hiddenSubmissions = 0
        switch step {
        case .covered:
            let rect = window.frame
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.arguments = [rect.minX, rect.minY, rect.width, rect.height].map { String(Double($0)) }
            cover = try await NSWorkspace.shared.openApplication(at: coverURL, configuration: configuration)
        case .minimized:
            window.performMiniaturize(nil)
        case .hidden:
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                               windowNumber: window.windowNumber, context: nil, characters: "h",
                                               charactersIgnoringModifiers: "h", isARepeat: false, keyCode: 4),
                  NSApp.mainMenu?.performKeyEquivalent(with: event) == true else {
                throw Failure("The native Hide Thrush keyboard equivalent was unavailable.")
            }
        }
        try await wait("WindowServer did not confirm \(step.rawValue)") { isObscured(step) }
        let initialModel = await actor.snapshot()
        guard let first = marker(in: initialModel) else { throw Failure("Missing shell PID marker.") }
        let other = frontmost
        let start = CACurrentMediaTime()
        repeat {
            guard isObscured(step), hiddenSubmissions == 0 else {
                throw Failure("\(step.rawValue) changed during observation or submitted \(hiddenSubmissions) frames.")
            }
            try await Task.sleep(for: .milliseconds(100))
        } while CACurrentMediaTime() - start < 32
        let elapsed = CACurrentMediaTime() - start
        let hiddenModel = await actor.snapshot()
        let generation = hiddenModel.generation
        guard let final = marker(in: hiddenModel), generation > initialModel.generation, final.pid == first.pid,
              final.tick >= first.tick + 20,
              hiddenSubmissions == 0 else { throw Failure("Shell or terminal output stalled while \(step.rawValue).") }
        phase = nil
        switch step {
        case .covered: cover?.terminate()
        case .minimized: window.deminiaturize(nil)
        case .hidden: NSApp.unhide(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        try await wait("A completed frame must include the output parsed during \(step.rawValue)") {
            visible && (lastCompleted ?? 0) >= generation
        }
        guard let revealed = marker(in: host.view.snapshot), revealed.pid == final.pid, revealed.tick >= final.tick else {
            throw Failure("The native display did not present the parsed shell output after reveal.")
        }
        return Interval(phase: step.rawValue, durationSeconds: elapsed, shellPID: final.pid, firstTick: first.tick,
                        finalTick: final.tick, hiddenSubmissions: hiddenSubmissions, hiddenGeneration: generation,
                        revealedGeneration: lastCompleted!, frontmostBundle: other)
    }

    private func marker(in snapshot: Terminal.Snapshot?) -> Marker? {
        guard let snapshot else { return nil }
        for row in snapshot.rows.reversed() {
            let fields = row.text.split(separator: " ")
            if fields.count == 3, fields[0] == "thrush-cover", let pid = Int(fields[1]), let tick = Int(fields[2]) {
                return Marker(pid: pid, tick: tick)
            }
        }
        return nil
    }
}
#endif
