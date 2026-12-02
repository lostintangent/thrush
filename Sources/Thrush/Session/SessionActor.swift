import Foundation
import QuartzCore
import ThrushCore

/// Applies a session’s output, orders its input and owns its terminal independently of its view.
package actor SessionActor {
    /// Changes a session sends to its visible view or headless reader.
    package enum Event: Equatable, Sendable {
        /// Read the next event to retry the WebSocket.
        case reconnecting
        /// Another WebSocket attachment took over the shell.
        case displaced
        /// The shell opened. A resumed WebSocket delivers its replay next.
        case ready(resumed: Bool)
        /// The old shell expired. Its normal screen is in history and the new shell accepts input.
        case replaced
        /// The terminal applied new program output, or a resize the WebSocket server answered.
        case output
        /// The terminal applied the WebSocket server's complete replay.
        case replay
        /// The session closed. Its final screen stays.
        case closed
    }

    package enum State: Equatable, Sendable {
        case idle, connecting, connected, closing, closed
        // Only the WebSocket protocol has retries, replay and attachment takeover.
        case reconnecting, awaitingReplay, displaced
    }

    enum TransportError: Error {
        case unexpectedMessage, concurrentRead, inactiveTransport, inputBufferFull
    }

    /// Carries the shell's output in and the session's writes out. Each transport runs on its
    /// session's actor.
    protocol Transport: AnyObject {
        /// Returns true when it starts opening.
        func show(userInitiated: Bool, in session: isolated SessionActor) -> Bool
        func hide(in session: isolated SessionActor)
        func nextEvent(in session: isolated SessionActor) async throws -> Event
        func send(_ input: Terminal.Input, in session: isolated SessionActor) async throws
        /// Applies the session's requested size once the shell can take it.
        func resize(in session: isolated SessionActor) async throws
        func close(in session: isolated SessionActor) async throws
        /// The app released the session while a suspended reader may still hold its actor.
        func release(in session: isolated SessionActor) async
    }

    let transport: any Transport
    package internal(set) var terminal: Terminal
    var requestedSize: Terminal.Size
    /// Opening, parking or closing a transport starts a new lifetime. Work begun in an earlier one is cancelled.
    var lifetime: UInt64 = 0
    // A native action may still be queued for the screen displayed before a replacement.
    var shellRevision: UInt64 = 0
    var lastWrite: Task<Void, Error>?

    package internal(set) var state: State {
        didSet { if TerminalSession.State(state) != TerminalSession.State(oldValue) { publishState() } }
    }
    var hasSeenReady = false
    /// When the first bytes that no update has carried yet arrived.
    var pendingReceipt: CFTimeInterval?
    /// The terminal applies every byte in the same turn that receives it.
    package private(set) var receivedBytes = 0

    private let observer: TerminalSession.MetadataObserver?
    private var reportedTitle = ""
    private var reportedState = TerminalSession.State.disconnected
    private var metadataRevision: UInt64 = 0

    init(transport: any Transport, size: Terminal.Size?, palette: Terminal.Palette, state: State,
         observer: TerminalSession.MetadataObserver?) {
        self.transport = transport
        self.state = state
        self.observer = observer
        let initialSize = size ?? .init(columns: 80, rows: 24)
        requestedSize = initialSize
        terminal = Terminal(size: initialSize, palette: palette)
    }

    /// Shows the session. Returns true when it starts opening a transport.
    /// Only a user action can reclaim a displaced shell. A closed session stays closed.
    @discardableResult
    package func show(userInitiated: Bool = false) -> Bool { transport.show(userInitiated: userInitiated, in: self) }

    func beginOpening(userInitiated: Bool = false) -> Bool {
        switch state {
        case .idle: break
        case .displaced where userInitiated: break
        default: return false
        }
        lifetime &+= 1
        return true
    }

    /// Throws when work begun at `stamp` belongs to an earlier lifetime.
    func checkLifetime(_ stamp: UInt64) throws {
        guard lifetime == stamp else { throw CancellationError() }
    }

    /// The view owns one event reader while visible.
    package func nextEvent() async throws -> Event {
        try Task.checkCancellation()
        return try await transport.nextEvent(in: self)
    }

    /// Encodes input using the program's current modes.
    package func send(_ input: Terminal.Input, forShell revision: UInt64? = nil) async throws {
        if let revision, revision != shellRevision { return }
        try await transport.send(input, in: self)
    }

    /// Remembers the latest measured grid, including while the transport is opening.
    package func sendResize(to size: Terminal.Size) async throws {
        requestedSize = size
        try await transport.resize(in: self)
    }

    package func hide() { transport.hide(in: self) }

    package func closeShell() async throws { try await transport.close(in: self) }

    func releaseSession() async { await transport.release(in: self) }

    func recordReceipt(of bytes: Data) {
        if pendingReceipt == nil { pendingReceipt = CACurrentMediaTime() }
        receivedBytes += bytes.count
    }

    func apply(_ bytes: Data) -> [UInt8] { terminal.write(Span(viewing: bytes.bytes)) }

    package func text(inRow row: Int) -> String { terminal.text(inRow: row) }
    package func snapshot() -> Terminal.Snapshot { terminal.snapshot() }

    /// Applies the app's theme. Its background decides whether the theme is dark or light, whatever
    /// colors the program set, and a program that set mode 2031 hears each change.
    package func setPalette(_ palette: Terminal.Palette, cursor: Terminal.RGB) async {
        terminal.palette = palette
        terminal.cursorColor = cursor
        let appearance: Terminal.Appearance = palette.background.isDark ? .dark : .light
        guard appearance != terminal.appearance else { return }
        terminal.appearance = appearance
        // A shell that isn't connected hears the current appearance once a resumed attachment activates.
        if state == .connected { try? await send(.appearance(appearance)) }
    }

    /// Records whether the view has keyboard focus and tells a program that asked. A shell that isn't
    /// attached hears the current focus when its replay sets mode 1004 again.
    package func setFocused(_ focused: Bool) async throws {
        guard terminal.isFocused != focused else { return }
        terminal.isFocused = focused
        try await send(.focus(focused))
    }

    /// A first attachment starts from a blank terminal with the app's theme and focus.
    func resetTerminal(size: Terminal.Size) {
        var next = Terminal(size: size, palette: terminal.palette, cursorColor: terminal.cursorColor)
        next.isFocused = terminal.isFocused
        next.appearance = terminal.appearance
        terminal = next
    }

    /// Tells the app the terminal's title, its state and any text the program copied. Once this returns
    /// for a closed session, the app has heard that it closed.
    func publishMetadata() async {
        guard let observer else { return }
        let title = terminal.title
        let state = TerminalSession.State(self.state)
        let copiedText = terminal.copiedText.take()
        guard title != reportedTitle || state != reportedState || copiedText != nil else { return }
        reportedTitle = title
        metadataRevision &+= 1
        await observer.apply(title: title, state: state, copiedText: copiedText, revision: metadataRevision)
        reportedState = state
    }

    /// Each change of state reaches the app at once, not with the session's next output.
    private func publishState() {
        guard let observer else { return }
        metadataRevision &+= 1
        let title = reportedTitle, state = TerminalSession.State(state), revision = metadataRevision
        Task { @MainActor in observer.apply(title: title, state: state, copiedText: nil, revision: revision) }
    }

    /// Keystrokes, terminal replies and resizes reach the transport in the order accepted.
    func orderWrite(_ operation: @escaping @Sendable (isolated SessionActor) async throws -> Void) -> Task<Void, Error> {
        let previous = lastWrite
        let next = Task {
            try await previous?.value
            try await operation(self)
        }
        lastWrite = next
        return next
    }
}
