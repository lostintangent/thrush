import Foundation
import Synchronization
import ThrushCore
import ThrushProtocol

/// Drives a client's ``ClientState``. It owns the terminal, the input that waits for a shell, the retry timer and the
/// connection to the shell, performs each action the state decides on and tells the view what changed.
package actor ClientActor {
    /// Changes a client sends to its visible view or headless reader.
    package enum Event: Equatable, Sendable {
        /// The WebSocket dropped, and the client waits to try again.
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
        /// The client closed. Its final screen stays.
        case closed
    }

    package typealias Status = ClientState.Status

    enum ConnectionError: Error {
        case unexpectedMessage, concurrentRead, inactiveConnection
    }

    /// Connects the client to its shell, over a WebSocket or the app's own PTY, and reports what happens as
    /// ``ClientState`` events. Each connection runs on its client's actor.
    protocol Connection: AnyObject {
        /// Whether the shell outlives its connection, so ending it while none is open takes a new one.
        var canReattach: Bool { get }
        /// Connects for `attachment`.
        func connect(attachment: Int, at size: Terminal.Size, in client: isolated ClientActor)
        /// Lets go of the connection. Returns the work that finishes letting go, if any remains.
        func disconnect(in client: isolated ClientActor) -> Task<Void, Error>?
        /// Queues a write on the connection, or returns nil when there's none.
        func write(_ write: Write, in client: isolated ClientActor) -> Task<Void, Error>?
        /// Waits for what the shell sends next and hands it to the client.
        func receive(in client: isolated ClientActor) async throws
        func hide(in client: isolated ClientActor)
        /// The app released the client while a suspended reader may still hold its actor.
        func release(in client: isolated ClientActor) async
    }

    enum Write: Sendable {
        case input([UInt8]), reply([UInt8]), resize(Terminal.Size), exit
    }

    let connection: any Connection
    private var state: ClientState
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

    /// The binary message a connection heard, until the state says what to do with it.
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
    /// Text the program copied that the app hasn't heard of yet. The client takes it from the terminal as each write
    /// returns, so a view's copy never keeps it alive.
    private var copiedText: String?
    /// Whether the program rang the bell, what it posted and which commands started and ended, since the app last
    /// heard. The client takes them from the terminal as each write returns, since the next write starts them over.
    private var rang = false
    private var notifications: [TerminalNotification] = []
    private var commandEvents: [Terminal.CommandEvent] = []

    private var queue: [ClientState.Event] = []
    private var started: [Task<Void, Error>] = []
    private var lastWrite: Task<Void, Error>?
    private let sleepForRetry: @Sendable (Duration) async throws -> Void
    private var retry: Task<Void, Never>?
    /// What the client types at the first prompt of the shell it starts.
    private let command: String?
    /// The attachment whose shell the client waits on to draw its first prompt, and the end of the wait for a shell
    /// that shows none.
    private var promptWait: (attachment: Int, timer: Task<Void, Never>)?

    /// Each view that attaches the client begins a lifetime on the main actor, and only the newest view's show and
    /// hide count. So a view SwiftUI removes as another takes the client, as when a tab moves to another window,
    /// leaves the client attached whichever of the two SwiftUI updates first.
    private let viewLifetimes = Atomic<UInt64>(0)

    /// Events go only to a view that shows the client. Showing or hiding it ends the reads begun before, which carry
    /// the count of shows and hides they began in.
    private var shown = false
    /// Where a client attached before any view shows it keeps each screen as the terminal takes it, for the view that
    /// shows it to draw in its first frame. A reader hears each change only once the app has heard of it on the main
    /// actor, which a launching app holds until its windows show.
    private var unshownOutput: OutputMailbox?
    private var events: [Event] = []
    private var showsAndHides: UInt64 = 0
    private var reading = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private let observer: TerminalClient.MetadataObserver?
    private var reported = TerminalClient.Metadata()
    private var reportedStatus = TerminalClient.Status.disconnected
    /// The status last sent the moment it changed, before ``publishMetadata()`` waits for the app to have it.
    private var publishedStatus = TerminalClient.Status.disconnected
    private var metadataRevision: UInt64 = 0
    /// The local addresses programs print. Reading the screen for them costs more than a read of a flood's output, so
    /// the client reads it a moment after output arrives, at most ten times a second.
    private var localAddresses = LocalAddresses()
    private var localAddressURLs: [URL] = []
    private var addressRead: Task<Void, Never>?

    init(connection: any Connection, size: Terminal.Size? = nil, palette: Terminal.Palette = .default,
         historyLimit: Int = 1_000, command: String? = nil,
         sleepForRetry: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         observer: TerminalClient.MetadataObserver? = nil) {
        self.connection = connection
        self.sleepForRetry = sleepForRetry
        self.observer = observer
        self.command = command
        state = ClientState(command: command != nil, paces: connection is PTYConnection)
        terminal = Terminal(size: size ?? .init(columns: 80, rows: 24), palette: palette, historyLimit: historyLimit)
    }

    deinit {
        retry?.cancel()
        promptWait?.timer.cancel()
    }

    /// Shows the client. Returns true when its status changes, as when it starts opening.
    /// Only a user action can reclaim a displaced shell. A closed client stays closed.
    @discardableResult
    package func show(userInitiated: Bool = false) -> Bool {
        restartReads(shown: true)
        let before = status
        handle(.show(reclaim: userInitiated))
        return status != before
    }

    /// Hides the client, unless a view other than the one whose `lifetime` this is attached it since.
    package func hide(lifetime: UInt64? = nil) {
        if let lifetime, !isNewest(lifetime) { return }
        restartReads(shown: false)
        connection.hide(in: self)
    }

    /// Begins the lifetime of a view that attaches the client, which its show and hide name.
    nonisolated func beginViewLifetime() -> UInt64 { viewLifetimes.wrappingAdd(1, ordering: .relaxed).newValue }

    /// Whether `lifetime` is the newest view's.
    func isNewest(_ lifetime: UInt64) -> Bool { viewLifetimes.load(ordering: .relaxed) == lifetime }

    /// Attaches the client at `size` before any view shows it, and reads its shell until one shows or hides it.
    func attach(at size: Terminal.Size, keepingScreensIn output: OutputMailbox) async {
        handle(.fit(size))
        show()
        unshownOutput = output
        while unshownOutput === output, (try? await nextEvent()) != nil {}
    }

    private func restartReads(shown: Bool) {
        self.shown = shown
        unshownOutput = nil
        events.removeAll()
        showsAndHides &+= 1
        reading = false
        wake()
    }

    /// The view owns one event reader while visible.
    package func nextEvent() async throws -> Event {
        guard !reading else { throw ConnectionError.concurrentRead }
        reading = true
        let stamp = showsAndHides
        defer { if showsAndHides == stamp { reading = false } }
        while true {
            try Task.checkCancellation()
            guard showsAndHides == stamp else { throw CancellationError() }
            if !events.isEmpty { return events.removeFirst() }
            switch status {
            case .idle, .displaced, .closed: throw ConnectionError.inactiveConnection
            case .waiting, .closing: await waitForChange()
            case .connecting, .resuming, .connected: try await connection.receive(in: self)
            }
        }
    }

    /// Encodes input using the program's current modes. Typed input waits for a shell that's opening or coming back.
    package func send(_ input: Terminal.Input, forShell revision: UInt64? = nil) async throws {
        if let revision, revision != shellRevision { return }
        let count: Int, typed: Bool
        switch input {
        case .text(let text), .paste(let text): (count, typed) = (text.utf8.count, true)
        case .key(.character(let character, _), _): (count, typed) = (UTF8.width(character), true)
        case .key: (count, typed) = (1, true)
        case .pointer, .focus, .appearance: (count, typed) = (0, false)
        }
        offered = input
        dropped = false
        let writes = handle(.input(count: count, typed: typed))
        offered = nil
        guard !dropped else { throw ConnectionError.inactiveConnection }
        for write in writes { try await write.value }
    }

    /// Remembers the latest measured grid, including while the shell is opening.
    package func sendResize(to size: Terminal.Size) async throws {
        for write in handle(.fit(size)) { try await write.value }
        // A PTY's answer lands as its write finishes.
        await publishMetadata()
    }

    /// Ends the shell from any status. The client is closed, or closes once its socket opens, when this returns.
    /// It returns once the exit has gone out, or after 3 seconds, while an exit still on its way keeps trying.
    package func closeShell() async {
        let writes = handle(.close(canReattach: connection.canReattach))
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

    func releaseClient() async {
        restartReads(shown: false)
        await connection.release(in: self)
    }

    /// Whether the next binary message is a replay, on a resumed socket or one the server is catching up.
    package var awaitingReplay: Bool { status == .resuming || state.catchingUp }

    /// Hands the state an event, performs the actions it decides on and returns the writes they started.
    @discardableResult
    func handle(_ event: ClientState.Event) -> [Task<Void, Error>] {
        queue.append(event)
        // A connection can report an event while an action runs, which the state hears once it's done with this one.
        guard queue.count == 1 else { return [] }
        while let event = queue.first {
            state.handle(event) { perform($0) }
            queue.removeFirst()
        }
        wake()
        defer { started.removeAll() }
        return started
    }

    /// Handles what a connection heard, then lets its writes go out and tells the app what changed. Returns the
    /// status the event left.
    @discardableResult
    func respond(to event: ClientState.Event) async -> Status {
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

    private func perform(_ action: ClientState.Action) {
        switch action {
        case .connect(let attachment, let size):
            connection.connect(attachment: attachment, at: size, in: self)
        case .disconnect:
            start(connection.disconnect(in: self))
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
            if !reply.isEmpty { start(connection.write(.reply(reply), in: self)) }
            emit(replay == nil ? .output : .replay)
            checkForPrompt()
            readAddressesSoon()
        case .resizeTerminal(let size):
            terminal.resize(to: size)
            emit(.output)
        case .sendResize(let size):
            start(connection.write(.resize(size), in: self))
        case .sendExit:
            start(connection.write(.exit, in: self))
        case .report:
            // Another attachment may have told the shell otherwise, so a program that asked hears the current appearance.
            if let appearance = terminal.appearance { write(.input(terminal.encode(.appearance(appearance)))) }
        case .wait(let milliseconds, let attachment):
            retry = Task { [weak self, sleepForRetry] in
                do { try await sleepForRetry(.milliseconds(milliseconds)) } catch { return }
                await self?.handle(.retry(attachment: attachment))
            }
        case .awaitPrompt(let milliseconds, let attachment):
            promptWait?.timer.cancel()
            let timer = Task { [weak self, sleepForRetry] in
                do { try await sleepForRetry(.milliseconds(milliseconds)) } catch { return }
                await self?.endPromptWait(attachment: attachment)
            }
            promptWait = (attachment, timer)
            checkForPrompt()
        case .schedule(let timer, let milliseconds):
            Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(milliseconds)) } catch { return }
                await self?.expire(timer: timer)
            }
        case .typeCommand:
            if let command { write(.input(terminal.encode(.text(command)) + terminal.encode(.key(.enter)))) }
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
            publishStatus(TerminalClient.Status(next, full: full))
        }
    }

    /// Tells the state once the shell's line editor reads its line, while it waits for one. The line editor turns on
    /// bracketed paste as it starts, as zsh and bash 5.1 do at every prompt, or draws a prompt after its mark. A mark
    /// a hook prints may come before the line editor does, while the terminal would still echo typing above the prompt.
    private func checkForPrompt() {
        guard let attachment = promptWait?.attachment,
              terminal.modes.bracketedPaste || terminal.promptMarked && terminal.cursorColumn > 0 else { return }
        endPromptWait(attachment: attachment)
    }

    private func endPromptWait(attachment: Int) {
        guard let wait = promptWait, wait.attachment == attachment else { return }
        wait.timer.cancel()
        promptWait = nil
        handle(.prompt(attachment: attachment))
    }

    /// Tells the state its timer ended, and whether the shell is sure to draw for the grid it took, as one at a prompt
    /// it draws again is.
    private func expire(timer: Int) {
        handle(.expire(timer: timer, willDraw: terminal.keepsPromptRows))
    }

    private func write(_ write: Write) {
        if case .input(let bytes) = write, bytes.isEmpty { return }
        start(connection.write(write, in: self))
    }

    private func start(_ task: Task<Void, Error>?) {
        if let task { started.append(task) }
    }

    private func emit(_ event: Event) {
        guard shown else { return }
        if hasScreen { unshownOutput?.keep(snapshot()) }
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

    /// Records a cell's size in the view's pixels, which a program hears when it asks.
    package func setCellPixels(_ cellPixels: (width: Int, height: Int)) {
        terminal.cellPixels = cellPixels
    }

    /// Records whether the view has keyboard focus and tells a program that asked. A shell that isn't
    /// connected hears the current focus when its replay sets mode 1004 again.
    package func setFocused(_ focused: Bool) async {
        if let report = terminal.setFocused(focused) { try? await send(report) }
    }

    /// Lets a check watch this client's wire from its next event. `applied` hears each binary message once the
    /// terminal has applied it, and `inputWrites` each input write as it begins.
    package func trace(applied: (@Sendable (Data) -> Void)? = nil, inputWrites: (@Sendable ([UInt8]) -> Void)? = nil) {
        appliedTrace = applied
        inputTrace = inputWrites
    }

    /// Tells the app the terminal's title, working directory, progress, grid and local addresses, the running program,
    /// the client's status, any text the program copied, whether it rang the bell or posted notifications, and which
    /// commands started and ended. Once this returns for a closed client, the app has heard that it closed.
    func publishMetadata() async {
        guard let observer else { return }
        let metadata = TerminalClient.Metadata(title: terminal.title, workingDirectory: terminal.workingDirectory,
                                                progress: terminal.progress, program: program,
                                                size: hasScreen ? terminal.size : nil,
                                                localAddresses: localAddressURLs,
                                                bracketsPaste: terminal.modes.bracketedPaste)
        let status = TerminalClient.Status(status, full: state.full)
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

    private func readAddressesSoon() {
        guard observer != nil, addressRead == nil else { return }
        addressRead = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            await self?.readAddresses()
        }
    }

    private func readAddresses() async {
        addressRead = nil
        let listed = localAddresses.addresses
        localAddresses.read(terminal)
        guard localAddresses.addresses != listed else { return }
        localAddressURLs = localAddresses.addresses.compactMap { URL(string: $0) }
        await publishMetadata()
    }

    /// Each change of status reaches the app at once, not with the client's next output.
    private func publishStatus(_ status: TerminalClient.Status) {
        guard let observer, status != publishedStatus else { return }
        publishedStatus = status
        metadataRevision &+= 1
        // The app hears that no program runs as it hears the client closed.
        var metadata = reported
        metadata.program = program
        let revision = metadataRevision
        Task { @MainActor in
            observer.apply(metadata, status: status, copiedText: nil, rang: false, notifications: [], commandEvents: [],
                           revision: revision)
        }
    }

    /// Keystrokes, terminal replies and resizes reach the connection in the order accepted. Each write checks for itself
    /// that its connection is still current, so one that fails doesn't stop the next.
    func orderWrite(_ operation: @escaping @Sendable (isolated ClientActor) async throws -> Void) -> Task<Void, Error> {
        let previous = lastWrite
        let next = Task {
            _ = await previous?.result
            try await operation(self)
        }
        lastWrite = next
        return next
    }
}
