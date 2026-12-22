#if os(macOS)
import AppKit
import QuartzCore
import Thrush

/// Opt-in check that times each typed key's echo in the packaged terminal window, over its client's WebSocket
/// to thrush-server's PTY, as a person types into a shell, Vim and Codex. A key's time starts at its event's timestamp,
/// which a thread off the main one takes, so a busy main thread counts. Its echo is the first frame that shows the
/// key's character just before the cursor, timed when the view submits that frame and when the display shows it.
/// Each line starts after a pause, as typing does.
@MainActor
final class MacEchoProbe {
    /// One key's echo, in milliseconds from its timestamp: when the view had handed the key to its client, when the
    /// program's echo reached the view, when the view submitted the frame that shows it, and when the display showed
    /// that frame. macOS gives no time for a frame that follows a second or more with none, so a key typed after a
    /// pause can have none.
    private struct Echo: Encodable {
        let sent, arrived, submitted: Double, presented: Double?
        let afterPause: Bool
    }
    private struct Program: Encodable { let name: String, echoes: [Echo] }
    private struct Report: Encodable { let refreshInterval: Double, programs: [Program] }

    /// The key whose echo hasn't shown yet, with what the cursor's row ends with once it does.
    private struct Pending {
        let typed: String, time: Double
        var arrived, submitted, presented: Double?
        var shown = false
    }

    /// The line each program takes, `lines` times. No letter comes twice in a row, so a key's echo always changes what
    /// the cursor's row ends with.
    private static let line = "the quick brown fox jumps over the lazy dog"
    private static let lines = 5
    /// How long the screen rests before each line, longer than macOS keeps a window's frames timed.
    private static let pause = 1.2
    /// The keys on a U.S. keyboard that type the line.
    private static let keyCodes: [Character: UInt16] = [
        "a": 0, "b": 11, "c": 8, "d": 2, "e": 14, "f": 3, "g": 5, "h": 4, "i": 34, "j": 38, "k": 40, "l": 37, "m": 46,
        "n": 45, "o": 31, "p": 35, "q": 12, "r": 15, "s": 1, "t": 17, "u": 32, "v": 9, "w": 13, "x": 7, "y": 16,
        "z": 6, " ": 49, "\r": 36, "\u{1b}": 53,
    ]

    private let host: E2EHost
    private let window: NSWindow
    private var ready = false
    private var pending: Pending?

    private init(_ host: E2EHost, _ window: NSWindow) {
        self.host = host
        self.window = window
    }

    static func startIfRequested(host: E2EHost, window: NSWindow) {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--echo"), index + 1 < arguments.count else { return }
        let destination = URL(fileURLWithPath: arguments[index + 1])
        let check = Self(host, window)
        check.observe()
        Task {
            do {
                let report = try await check.run()
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(report).write(to: destination, options: .atomic)
                NSApp.terminate(nil)
            } catch {
                FileHandle.standardError.write(Data("Echo check failed: \(error)\n".utf8))
                exit(EXIT_FAILURE)
            }
        }
    }

    private func observe() {
        host.onReady = { [weak self] _ in self?.ready = true }
        host.onOutput = { [weak self] in
            guard let self, var key = pending, key.arrived == nil, shows(key.typed) else { return }
            key.arrived = CACurrentMediaTime()
            pending = key
        }
        host.view.onFrameSubmitted = { [weak self] time, _, _ in
            guard let self, var key = pending, key.submitted == nil, shows(key.typed) else { return }
            key.submitted = time
            pending = key
        }
        host.view.onFrame = { [weak self] frame in
            guard let self, var key = pending, !key.shown, frame.submittedAt == key.submitted else { return }
            key.presented = frame.presentedTime
            key.shown = true
            pending = key
        }
    }

    /// The text on the cursor's row before the cursor, as the view shows it. A program can move the cursor past a space
    /// without writing it, as Codex does over an erased cell, so the cells the cursor passed read as spaces.
    private var beforeCursor: String {
        guard let shown = host.view.viewport.terminal else { return "" }
        let before = shown.text(inRow: shown.cursorRow).prefix(shown.cursorColumn)
        return before + String(repeating: " ", count: max(0, shown.cursorColumn - before.count))
    }

    private func shows(_ typed: String) -> Bool { beforeCursor.hasSuffix(typed) }

    private func screenContains(_ text: String) -> Bool {
        guard let shown = host.view.viewport.terminal else { return false }
        return (0..<shown.size.rows).contains { shown.text(inRow: $0).contains(text) }
    }

    /// Waits for `predicate`, failing once `seconds` pass.
    private func wait(_ description: String, seconds: Double = 30, until predicate: () -> Bool) async throws {
        let deadline = CACurrentMediaTime() + seconds
        while !predicate() {
            guard CACurrentMediaTime() < deadline else {
                throw Failure("\(description); the cursor's row reads \(String(beforeCursor).debugDescription).")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Waits until the screen hasn't changed for `seconds`.
    private func settle(_ seconds: Double = 1) async throws {
        var generation = host.view.viewport.terminal?.generation
        var since = CACurrentMediaTime()
        try await wait("The screen must settle", seconds: 60) {
            let now = host.view.viewport.terminal?.generation
            if now != generation { (generation, since) = (now, CACurrentMediaTime()) }
            return CACurrentMediaTime() - since >= seconds
        }
    }

    private func run() async throws -> Report {
        try await wait("The terminal must have a usable shell") { ready && window.isVisible }
        // A person types into the key window of the app in front. macOS can refuse a background launch the front, and
        // then lets the app have it once it opens its own bundle.
        var reopened = false
        let start = CACurrentMediaTime()
        try await wait("The window must take the keyboard") {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            if !reopened, CACurrentMediaTime() - start > 2, !NSApp.isActive {
                reopened = true
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
            }
            return window.isKeyWindow && NSApp.isActive
                && (window.firstResponder as? NSView)?.isDescendant(of: host.view) == true
        }
        var programs: [Program] = []

        try await wait("The shell must show its prompt") { beforeCursor == "thrush$ " }
        var echoes: [Echo] = []
        for _ in 0..<Self.lines {
            try await settle(Self.pause)
            echoes += try await type()
            try press("u", control: true)
            try await wait("Ctrl-U must clear the shell's line") { beforeCursor == "thrush$ " }
        }
        programs.append(Program(name: "shell", echoes: echoes))

        try NativeWorkflowActions.input(.text("vim\r"), view: host.view)
        try await wait("Vim must start") { host.view.viewport.terminal?.isAlternate == true && screenContains("~") }
        try await settle()
        try press("i")
        echoes = []
        for line in 0..<Self.lines {
            if line > 0 {
                try press("\r")
                try await wait("Vim must start a new line") { host.view.viewport.terminal?.cursorRow == line }
            }
            try await settle(Self.pause)
            echoes += try await type()
        }
        programs.append(Program(name: "vim", echoes: echoes))
        try press("\u{1b}")
        try NativeWorkflowActions.input(.text(":q!\r"), view: host.view)
        try await wait("Vim must quit to the prompt") {
            host.view.viewport.terminal?.isAlternate == false && beforeCursor.hasSuffix("thrush$ ")
        }

        try NativeWorkflowActions.input(.text("codex\r"), view: host.view)
        try await wait("Codex must start", seconds: 150) {
            screenContains("OpenAI Codex") && screenContains("Ask Codex to do anything")
        }
        echoes = []
        for _ in 0..<Self.lines {
            try await settle(Self.pause)
            echoes += try await type()
            try press("u", control: true)
            try await wait("Ctrl-U must clear Codex's composer") { !screenContains(Self.line) }
        }
        programs.append(Program(name: "codex", echoes: echoes))

        let rate = window.screen?.maximumFramesPerSecond ?? 60
        return Report(refreshInterval: 1000 / Double(rate), programs: programs)
    }

    /// Types the line one key at a time, each once the one before has shown, and returns each key's echo. The first
    /// key comes after the pause before the line.
    private func type() async throws -> [Echo] {
        var typed = "", echoes: [Echo] = []
        for character in Self.line {
            guard !shows(typed + String(character)) else {
                throw Failure("The cursor's row already ended with \((typed + String(character)).debugDescription).")
            }
            typed.append(character)
            // A person's key comes at any moment in the display's refresh, and the system stamps it before the main
            // thread hears of it.
            let time = await Task.detached {
                try? await Task.sleep(for: .milliseconds(Int.random(in: 40...140)))
                return CACurrentMediaTime()
            }.value
            pending = Pending(typed: typed, time: time)
            try press(character, at: time)
            let sent = CACurrentMediaTime()
            try await wait("The key \(String(character).debugDescription) must show", seconds: 5) { pending?.shown == true }
            guard let key = pending, let arrived = key.arrived, let submitted = key.submitted else {
                throw Failure("The key \(String(character).debugDescription) showed in no frame.")
            }
            pending = nil
            func since(_ end: Double) -> Double { (end - time) * 1000 }
            echoes.append(Echo(sent: since(sent), arrived: since(arrived), submitted: since(submitted),
                               presented: key.presented.map(since), afterPause: echoes.isEmpty))
        }
        return echoes
    }

    /// Sends a key down to the window as the system would, stamped `time`.
    private func press(_ key: Character, control: Bool = false, at time: Double = CACurrentMediaTime()) throws {
        guard let code = Self.keyCodes[key], let ascii = key.asciiValue else { throw Failure("No key types \(key).") }
        let characters = control ? String(UnicodeScalar(ascii & 0x1f)) : String(key)
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: control ? .control : [],
                                           timestamp: time, windowNumber: window.windowNumber, context: nil,
                                           characters: characters, charactersIgnoringModifiers: String(key),
                                           isARepeat: false, keyCode: code) else {
            throw Failure("AppKit could not create a key event for \(key).")
        }
        window.sendEvent(event)
    }
}
#endif
