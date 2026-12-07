import Foundation
import ThrushCore
import ThrushProtocol

/// Drives a session's ``SessionState``. It owns the terminal, the input that waits for a shell, the retry timer and the
/// transport to the shell, performs each action the state decides on and tells the view what changed.
package actor SessionActor {
    /// Changes a session sends to its visible view or headless reader.
    package enum Event: Equatable, Sendable {
        /// The WebSocket dropped, and the session waits to try again.
        case reconnecting
        /// Another WebSocket attachment took over the shell.
        case displaced
        /// The shell opened. A resumed WebSocket delivers its replay next.
        case ready(resumed: Bool)
        /// The old shell expired. Its normal screen is in history and the new shell accepts input.
        case replaced
        /// The terminal applied new program output, or a resize the shell answered.
        case output
        /// The terminal applied the WebSocket server's complete replay.
        case replay
        /// The session closed. Its final screen stays.
        case closed
    }

    package typealias Status = SessionState.Status

    enum TransportError: Error {
        case unexpectedMessage, concurrentRead, inactiveTransport
    }

    /// Connects the session to its shell, over a WebSocket or the app's own transport, and reports what happens as
    /// ``SessionState`` events. Each transport runs on its session's actor.
    protocol Transport: AnyObject {
        /// Whether the shell outlives its connection, so ending it while none is open takes a new one.
        var canReattach: Bool { get }
        /// Connects for `attachment`.
        func connect(attachment: Int, at size: Terminal.Size, in session: isolated SessionActor)
        /// Lets go of the connection. Returns the work that finishes letting go, if any remains.
        func disconnect(in session: isolated SessionActor) -> Task<Void, Error>?
        /// Queues a write on the connection, or returns nil when there's none.
        func write(_ write: Write, in session: isolated SessionActor) -> Task<Void, Error>?
        /// Waits for what the shell sends next and hands it to the session.
        func receive(in session: isolated SessionActor) async throws
        func hide(in session: isolated SessionActor)
        /// The app released the session while a suspended reader may still hold its actor.
        func release(in session: isolated SessionActor) async
    }

    enum Write: Sendable {
        case input([UInt8]), reply([UInt8]), resize(Terminal.Size), exit
    }

    let transport: any Transport
    private var state = SessionState()
    package var status: Status { state.status }
    package internal(set) var terminal: Terminal
    // A native action may still be queued for the screen displayed before a replacement.
    var shellRevision: UInt64 = 0
    /// Whether bytes arrived that no update has carried yet.
    var pendingBytes = false
    /// The terminal applies every byte in the same turn that receives it.
    package private(set) var receivedBytes = 0
    /// Includes failed opens and retries.
    package internal(set) var socketAttempts = 0
    /// Hear each binary message once the terminal has applied it, and each input write as it begins.
    private var appliedTrace: (@Sendable (Data) -> Void)?
    private(set) var inputTrace: (@Sendable ([UInt8]) -> Void)?

    /// The binary message a transport heard, until the state says what to do with it.
    var binary: Data?
    /// How many rows of history the server keeps, as its ready last said, which the terminal keeps too so a replay
    /// brings back every row. It's nil until a server says.
    var serverHistoryLimit: Int?
    /// The program running in the shell, as its server last said.
    var program: String?
    /// Input for the program, until the state says whether to send, hold or drop it.
    private var offered: Terminal.Input?
    private var dropped = false
    /// Typed input that waits for a shell, encoded only once it can be sent.
    private var held: [Terminal.Input] = []
    private(set) var hasScreen = false
    /// Text the program copied that the app hasn't heard of yet. The session takes it from the terminal as each write
    /// returns, so a view's copy never keeps it alive.
    private var copiedText: String?
    /// Whether the program rang the bell, what it posted and which commands started and ended, since the app last
    /// heard. The session takes them from the terminal as each write returns, since the next write starts them over.
    private var rang = false
    private var notifications: [TerminalNotification] = []
    private var commandEvents: [Terminal.CommandEvent] = []

    private var queue: [SessionState.Event] = []
    private var started: [Task<Void, Error>] = []
    private var lastWrite: Task<Void, Error>?
    private let sleepForRetry: @Sendable (Duration) async throws -> Void
    private var retry: Task<Void, Never>?

    /// Events go only to a view that shows the session. Showing or hiding it starts a new lifetime, which ends the
    /// reads begun in an earlier one.
    private var shown = false
    private var events: [Event] = []
    private(set) var lifetime: UInt64 = 0
    private var reading = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private let observer: TerminalSession.MetadataObserver?
    private var reported = TerminalSession.Metadata()
    private var reportedStatus = TerminalSession.Status.disconnected
    /// The status last sent the moment it changed, before ``publishMetadata()`` waits for the app to have it.
    private var publishedStatus = TerminalSession.Status.disconnected
    private var metadataRevision: UInt64 = 0

    init(transport: any Transport, size: Terminal.Size? = nil, palette: Terminal.Palette = .default,
         historyLimit: Int = 1_000,
         sleepForRetry: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         observer: TerminalSession.MetadataObserver? = nil) {
        self.transport = transport
        self.sleepForRetry = sleepForRetry
        self.observer = observer
        terminal = Terminal(size: size ?? .init(columns: 80, rows: 24), palette: palette, historyLimit: historyLimit)
    }

    deinit { retry?.cancel() }

    /// Shows the session. Returns true when its status changes, as when it starts opening.
    /// Only a user action can reclaim a displaced shell. A closed session stays closed.
    @discardableResult
    package func show(userInitiated: Bool = false) -> Bool {
        beginLifetime(shown: true)
        let before = status
        handle(.show(reclaim: userInitiated))
        return status != before
    }

    /// Hides the session. A view names the lifetime its show began, so a view SwiftUI removes after another view has
    /// shown the session, as when a tab moves to another window, leaves that view's attachment alone.
    package func hide(lifetime begun: UInt64? = nil) {
        if let begun, begun != lifetime { return }
        beginLifetime(shown: false)
        transport.hide(in: self)
    }

    private func beginLifetime(shown: Bool) {
        self.shown = shown
        events.removeAll()
        lifetime &+= 1
        reading = false
        wake()
    }

    /// The view owns one event reader while visible.
    package func nextEvent() async throws -> Event {
        guard !reading else { throw TransportError.concurrentRead }
        reading = true
        let stamp = lifetime
        defer { if lifetime == stamp { reading = false } }
        while true {
            try Task.checkCancellation()
            guard lifetime == stamp else { throw CancellationError() }
            if !events.isEmpty { return events.removeFirst() }
            switch status {
            case .idle, .displaced, .closed: throw TransportError.inactiveTransport
            case .waiting, .closing: await waitForChange()
            case .connecting, .resuming, .connected: try await transport.receive(in: self)
            }
        }
    }

    /// Encodes input using the program's current modes. Typed input waits for a shell that's opening or coming back.
    package func send(_ input: Terminal.Input, forShell revision: UInt64? = nil) async throws {
        if let revision, revision != shellRevision { return }
        let count: Int, typed: Bool
        switch input {
        case .text(let text), .paste(let text): (count, typed) = (text.utf8.count, true)
        case .key(.character(let character), _): (count, typed) = (character.utf8.count, true)
        case .key: (count, typed) = (1, true)
        case .pointer, .focus, .appearance: (count, typed) = (0, false)
        }
        offered = input
        dropped = false
        let writes = handle(.input(count: count, typed: typed))
        offered = nil
        guard !dropped else { throw TransportError.inactiveTransport }
        for write in writes { try await write.value }
    }

    /// Remembers the latest measured grid, including while the shell is opening.
    package func sendResize(to size: Terminal.Size) async throws {
        for write in handle(.fit(size)) { try await write.value }
        // An app transport's answer lands as its write finishes.
        await publishMetadata()
    }

    /// Ends the shell from any status. The session is closed, or closes once its socket opens, when this returns.
    /// It returns once the exit has gone out, or after 3 seconds, while an exit still on its way keeps trying.
    package func closeShell() async {
        let writes = handle(.close(canReattach: transport.canReattach))
        // A server that doesn't answer mustn't hold up an app that's dismissing its terminal.
        let (finished, finish) = AsyncStream<Never>.makeStream()
        Task {
            for write in writes { _ = await write.result }
            finish.finish()
        }
        let limit = Task {
            try? await Task.sleep(for: .seconds(3))
            finish.finish()
        }
        for await _ in finished {}
        limit.cancel()
        await publishMetadata()
    }

    func releaseSession() async {
        beginLifetime(shown: false)
        await transport.release(in: self)
    }

    /// Whether the next binary message is a replay, on a resumed socket or one the server is catching up.
    package var awaitingReplay: Bool { status == .resuming || state.catchingUp }

    /// Hands the state an event, performs the actions it decides on and returns the writes they started.
    @discardableResult
    func handle(_ event: SessionState.Event) -> [Task<Void, Error>] {
        queue.append(event)
        // A transport can report an event while an action runs, which the state hears once it's done with this one.
        guard queue.count == 1 else { return [] }
        while let event = queue.first {
            state.handle(event) { perform($0) }
            queue.removeFirst()
        }
        wake()
        defer { started.removeAll() }
        return started
    }

    /// Handles what a transport heard, then lets its writes go out and tells the app what changed. Returns the
    /// status the event left.
    @discardableResult
    func respond(to event: SessionState.Event) async -> Status {
        let writes = handle(event)
        binary = nil
        let status = status
        await settle(writes)
        return status
    }

    private func settle(_ writes: [Task<Void, Error>]) async {
        for write in writes { _ = await write.result }
        await publishMetadata()
    }

    private func perform(_ action: SessionState.Action) {
        switch action {
        case .connect(let attachment, let size):
            transport.connect(attachment: attachment, at: size, in: self)
        case .disconnect:
            start(transport.disconnect(in: self))
            // A write stuck on the old connection mustn't hold up the next one's.
            lastWrite = nil
        case .send:
            if let offered { write(.input(terminal.encode(offered))) }
        case .hold:
            if let offered { held.append(offered) }
        case .drop:
            dropped = true
        case .release:
            // The program's modes by now decide each key's bytes.
            for input in held { write(.input(terminal.encode(input))) }
            held.removeAll()
        case .discard:
            held.removeAll()
        case .reset(let size):
            terminal.prepareForReplay(at: size, historyLimit: serverHistoryLimit)
            hasScreen = true
            pendingBytes = false
            emit(.ready(resumed: false))
        case .startNewShell(let size):
            shellRevision &+= 1
            terminal.startNewShell(at: size, historyLimit: serverHistoryLimit)
            hasScreen = true
            pendingBytes = false
            emit(.replaced)
        case .write(let replay):
            guard let bytes = binary else { return }
            binary = nil
            if let replay {
                // The last screen stays visible until the complete replay can replace it.
                terminal.prepareForReplay(at: replay, historyLimit: serverHistoryLimit)
                hasScreen = true
            }
            pendingBytes = true
            receivedBytes += bytes.count
            let reply = terminal.write(Span(viewing: bytes.bytes))
            if let text = terminal.copiedText.take() { copiedText = text }
            rang = rang || terminal.bells > 0
            notifications += terminal.notifications
            // A replay marks again the commands it restores, which the app heard, if at all, as each happened.
            if replay == nil { commandEvents += terminal.commandEvents }
            appliedTrace?(bytes)
            // The reply reports this moment's focus, so it's queued before a later focus report can overtake it.
            if !reply.isEmpty { start(transport.write(.reply(reply), in: self)) }
            emit(replay == nil ? .output : .replay)
        case .resizeTerminal(let size):
            terminal.resize(to: size)
            emit(.output)
        case .sendResize(let size):
            start(transport.write(.resize(size), in: self))
        case .sendExit:
            start(transport.write(.exit, in: self))
        case .report:
            // Another attachment may have told the shell otherwise, so a program that asked hears the current appearance.
            if let appearance = terminal.appearance { write(.input(terminal.encode(.appearance(appearance)))) }
        case .wait(let milliseconds, let attachment):
            retry = Task { [weak self, sleepForRetry] in
                do { try await sleepForRetry(.milliseconds(milliseconds)) } catch { return }
                await self?.handle(.retry(attachment: attachment))
            }
        case .status(let next, let full):
            if next != .waiting {
                retry?.cancel()
                retry = nil
            }
            switch next {
            case .resuming: emit(.ready(resumed: true))
            case .waiting: emit(.reconnecting)
            case .displaced: emit(.displaced)
            case .closed:
                program = nil
                emit(.closed)
            case .idle, .connecting, .connected, .closing: break
            }
            publishStatus(TerminalSession.Status(next, full: full))
        }
    }

    private func write(_ write: Write) {
        if case .input(let bytes) = write, bytes.isEmpty { return }
        start(transport.write(write, in: self))
    }

    private func start(_ task: Task<Void, Error>?) {
        if let task { started.append(task) }
    }

    private func emit(_ event: Event) {
        guard shown else { return }
        // A view reads the latest screen, so it needs one of these however many arrived.
        if event == .output || event == .reconnecting, events.last == event { return }
        events.append(event)
    }

    func waitForChange() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiting.append($0) }
        } onCancel: {
            Task { await self.wake() }
        }
    }

    private func wake() {
        let waiting = waiting
        self.waiting.removeAll()
        for reader in waiting { reader.resume() }
    }

    package func text(inRow row: Int) -> String { terminal.text(inRow: row) }
    package func snapshot() -> Terminal { terminal.snapshot() }

    /// Applies the app's theme. Its background decides whether the theme is dark or light, whatever
    /// colors the program set, and a program that set mode 2031 hears each change.
    package func setPalette(_ palette: Terminal.Palette, cursor: Terminal.RGB) async {
        // A shell that isn't connected hears the current appearance once a resumed attachment activates.
        if let report = terminal.setPalette(palette, cursor: cursor) { try? await send(report) }
    }

    /// Records whether the view has keyboard focus and tells a program that asked. A shell that isn't
    /// connected hears the current focus when its replay sets mode 1004 again.
    package func setFocused(_ focused: Bool) async {
        if let report = terminal.setFocused(focused) { try? await send(report) }
    }

    /// Lets a check watch this session's wire from its next event. `applied` hears each binary message once the
    /// terminal has applied it, and `inputWrites` each input write as it begins.
    package func trace(applied: (@Sendable (Data) -> Void)? = nil, inputWrites: (@Sendable ([UInt8]) -> Void)? = nil) {
        appliedTrace = applied
        inputTrace = inputWrites
    }

    /// Tells the app the terminal's title, working directory, progress and grid, the running program, the session's
    /// status, any text the program copied, whether it rang the bell or posted notifications, and which commands
    /// started and ended. Once this returns for a closed session, the app has heard that it closed.
    func publishMetadata() async {
        guard let observer else { return }
        let metadata = TerminalSession.Metadata(title: terminal.title, workingDirectory: terminal.workingDirectory,
                                                progress: terminal.progress, program: program,
                                                size: hasScreen ? terminal.size : nil)
        let status = TerminalSession.Status(status, full: state.full)
        let copiedText = copiedText.take()
        let rang = rang, notifications = notifications, commandEvents = commandEvents
        self.rang = false
        self.notifications = []
        self.commandEvents = []
        guard metadata != reported || status != reportedStatus || copiedText != nil || rang || !notifications.isEmpty
            || !commandEvents.isEmpty
        else { return }
        reported = metadata
        metadataRevision &+= 1
        await observer.apply(metadata, status: status, copiedText: copiedText, rang: rang, notifications: notifications,
                             commandEvents: commandEvents, revision: metadataRevision)
        reportedStatus = status
    }

    /// Each change of status reaches the app at once, not with the session's next output.
    private func publishStatus(_ status: TerminalSession.Status) {
        guard let observer, status != publishedStatus else { return }
        publishedStatus = status
        metadataRevision &+= 1
        // The app hears that no program runs as it hears the session closed.
        var metadata = reported
        metadata.program = program
        let revision = metadataRevision
        Task { @MainActor in
            observer.apply(metadata, status: status, copiedText: nil, rang: false, notifications: [], commandEvents: [],
                           revision: revision)
        }
    }

    /// Keystrokes, terminal replies and resizes reach the transport in the order accepted. Each write checks for itself
    /// that its connection is still current, so one that fails doesn't stop the next.
    func orderWrite(_ operation: @escaping @Sendable (isolated SessionActor) async throws -> Void) -> Task<Void, Error> {
        let previous = lastWrite
        let next = Task {
            _ = await previous?.result
            try await operation(self)
        }
        lastWrite = next
        return next
    }
}
