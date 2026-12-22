import ThrushCore

/// The client's end of the terminal protocol. A driver hands it what happens, one event at a time, and performs the
/// actions it returns in order. It never touches a socket, a timer or a terminal itself, so every platform's client
/// decides the same way.
///
/// Each socket the client asks for gets a new attachment number, and it ignores events from any socket but the
/// current one.
package struct ClientState: Sendable {
    /// Where the client is. The browser's client numbers each status by its raw value, in this order.
    package enum Status: Int, Sendable {
        /// No view holds the client, so it holds no socket.
        case idle
        /// A socket is open or opening, and the server hasn't said which shell it is.
        case connecting
        /// The server resumed the shell, and its replay is the next binary message.
        case resuming
        /// Input and resizes reach the shell.
        case connected
        /// The socket dropped, and the client waits to try again.
        case waiting
        /// Another client took the shell. Only a person's keystroke or click takes it back.
        case displaced
        /// The client asked the server to end the shell and waits for its socket to do it on.
        case closing
        /// The shell ended or the client closed it. The final screen stays.
        case closed
    }

    package enum Event: Sendable {
        /// A view attaches the client, or attaches it again as a person comes back to it. `reclaim` is a person's
        /// deliberate act, which takes a displaced shell back.
        case attach(reclaim: Bool)
        /// No view holds the client any longer.
        case detach
        /// The socket opened, which a driver reports before anything the server sends on it.
        case opened(attachment: Int)
        case ready(attachment: Int, resumed: Bool)
        /// A binary message, which the driver keeps until an action says what to do with it.
        case binary(attachment: Int)
        /// The server's answer to a resize, at its place in the output.
        case answer(attachment: Int, Terminal.Size)
        case exit(attachment: Int)
        /// The socket closed or failed with `code`.
        case dropped(attachment: Int, code: Int)
        /// The server sent something the protocol doesn't allow.
        case malformed(attachment: Int)
        /// Input for the program, `count` bytes long. Typed input, a key, text or a paste, waits for a shell while
        /// there's none, and for the client's command while it has one to type. Other input, such as a focus report or
        /// a click, goes only to a connected shell.
        case input(count: Int, typed: Bool)
        /// The view's grid changed.
        case fit(Terminal.Size)
        /// The app ends the shell. `canReattach` says whether the shell outlives its socket, so ending it while no
        /// socket is open takes a new one to send exit on.
        case close(canReattach: Bool)
        /// The terminal shows its shell's prompt. The driver says so only while the client has a `command` to type.
        case prompted
        /// The timer `timer` ended, while the app's PTY's program `willDraw` for its grid if it hasn't, as a shell at a
        /// prompt it draws again whole will, which the terminal knows.
        case expire(timer: Int, willDraw: Bool = false)
    }

    package enum Action: Equatable, Sendable {
        /// Opens a socket at `size` for attachment `attachment`.
        case connect(attachment: Int, Terminal.Size)
        /// Closes the current socket.
        case disconnect
        /// Sends the input.
        case send
        /// Keeps the input for the next shell.
        case hold
        /// Drops the input.
        case drop
        /// Encodes the held input under the program's modes by now and sends it, in order.
        case release
        /// Drops the held input.
        case discard
        /// Starts a blank terminal at `size`.
        case reset(Terminal.Size)
        /// Keeps the previous shell's screen in history and starts a new shell's screen at `size`.
        case startNewShell(Terminal.Size)
        /// Writes the binary message to the terminal, and its reply to the socket. A replay readies the terminal at
        /// `replayAt` first.
        case write(replayAt: Terminal.Size? = nil)
        /// Resizes the terminal, at this point in the output.
        case resizeTerminal(Terminal.Size)
        /// Sends the resize control.
        case sendResize(Terminal.Size)
        /// Sends the exit control.
        case sendExit
        /// Sends the focus and appearance reports the program asked for.
        case report
        /// Types the client's command and Return.
        case typeCommand
        /// The client's status changed. `full` says the server turned the last socket away because it has every
        /// shell it allows open, which holds while the client tries again.
        case status(Status, full: Bool = false)
        /// Hands back `expire(timer:)` after `milliseconds`.
        case schedule(timer: Int, milliseconds: Int)
    }

    package private(set) var status = Status.idle
    /// Whether the server was full at the last try. It holds while the next try connects, so the status stays put.
    package private(set) var full = false
    private var attachment = 0
    private var opened = false
    /// The grid the view wants.
    private var requested = Terminal.Size(columns: 80, rows: 24)
    /// The grid the server last heard, in the socket's URL or a resize.
    private var sent = Terminal.Size(columns: 80, rows: 24)
    /// Paces the grids an app's PTY hears, whose program hears each straight from the client, as a server paces its
    /// shell's. Over a socket it's nil, since the server paces.
    private var pacer: GridPacer?
    /// Counts events and waits, to number each timer.
    private var clock = 0
    /// The timer that ends the client's wait, to try again or for its shell's first prompt, so an earlier one's end does
    /// nothing.
    private var timer = 0
    /// The grid the terminal has, which changes only where the server's output says so.
    private var applied = Terminal.Size(columns: 80, rows: 24)
    /// Whether the server is catching a connected socket up after it fell behind, so the next binary message is a replay.
    package private(set) var catchingUp = false
    private var hasSeenReady = false
    private var held = (count: 0, bytes: 0)
    private var retryDelay = 250
    /// Whether the client has a command to type at the first prompt of the shell it starts. It types it once, and
    /// never into a shell it resumes without having started or one that replaces it. Keys typed before it follow it.
    package private(set) var command: Bool

    /// Whether the client holds a socket, open or opening.
    private var socket: Bool { status == .connecting || status == .resuming || status == .connected || status == .closing }

    /// A client that `paces` reaches its program through the app's PTY.
    package init(command: Bool = false, paces: Bool = false) {
        self.command = command
        if paces { pacer = GridPacer(size: sent) }
    }

    package mutating func handle(_ event: Event, _ perform: (Action) -> Void) {
        clock &+= 1
        switch event {
        case .attach(let reclaim):
            // A person who comes back to a client that waits to try again doesn't wait out the delay.
            if status == .idle || status == .waiting || (status == .displaced && reclaim) { connect(perform) }
        case .detach:
            if status != .displaced && status != .closing && status != .closed { park(.idle, perform) }
        case .opened(let a):
            guard a == attachment else { return }
            opened = true
            if status == .closing { finishClose(perform) }
        case .ready(let a, let resumed):
            guard a == attachment else { return }
            switch status {
            case .connecting:
                // A fresh ready after the client has seen one means the server replaced a shell that ended.
                let replaced = hasSeenReady && !resumed
                // A shell resumed at the first ready was already running, so the client didn't start it.
                if replaced || (resumed && !hasSeenReady) { command = false }
                hasSeenReady = true
                retryDelay = 250
                if resumed {
                    enter(.resuming, perform)
                } else {
                    if replaced {
                        discardHeld(perform)
                        perform(.startNewShell(sent))
                    } else {
                        perform(.reset(sent))
                    }
                    applied = sent
                    activate(perform)
                }
            case .connected where resumed && !catchingUp:
                // The server is catching this socket up after it fell behind.
                catchingUp = true
            default: park(.idle, perform)
            }
        case .binary(let a):
            guard a == attachment else { return }
            switch status {
            case .resuming:
                applied = sent
                perform(.write(replayAt: sent))
                activate(perform)
            case .connected:
                let caughtUp = catchingUp
                catchingUp = false
                perform(.write(replayAt: caughtUp ? applied : nil))
                if caughtUp { resizeIfNeeded(perform) }
                pace(.wrote, perform)
            default: park(.idle, perform)
            }
        case .answer(let a, let size):
            guard a == attachment else { return }
            guard status == .connected else { return park(.idle, perform) }
            applied = size.clamped
            perform(.resizeTerminal(applied))
        case .exit(let a):
            if a == attachment { park(.closed, perform) }
        case .dropped(let a, let code):
            guard a == attachment else { return }
            newAttachment()
            if status == .closing { return enter(.closed, perform) }
            // 4000 means another client took the shell.
            if code == 4000 {
                discardHeld(perform)
                retryDelay = 250
                enter(.displaced, perform)
            } else {
                wait(retryDelay, perform)
                retryDelay = min(retryDelay * 2, 4_000)
                // 4001 means the server is full, and the next try finds room once another client lets go.
                enter(.waiting, full: code == 4001, perform)
            }
        case .malformed(let a):
            if a == attachment { park(.idle, perform) }
        case .input(let count, let typed):
            if status == .connected && !(typed && command) { return perform(.send) }
            // A view takes keys as it shows, which can be before it attaches its client, so they wait while idle too.
            guard typed, status != .closing, status != .closed,
                  held.count < 256, count <= 65_536 - held.bytes else { return perform(.drop) }
            held = (held.count + 1, held.bytes + count)
            perform(.hold)
            // A keystroke takes a displaced shell back, and skips the wait before another try.
            if status == .displaced || status == .waiting { connect(perform) }
        case .fit(let size):
            requested = size.clamped
            if status == .connected && !catchingUp { resizeIfNeeded(perform) }
        case .prompted:
            if status == .connected { typeCommand(perform) }
        case .expire(let ended, let willDraw):
            switch status {
            case .waiting where ended == timer: connect(perform)
            // A shell that shows no prompt gets the command anyway.
            case .connected where ended == timer: typeCommand(perform)
            case .connected: pace(.expire(timer: ended, willDraw: willDraw), perform)
            default: return
            }
        case .close(let canReattach):
            switch status {
            case .closing, .closed: return
            case .idle, .waiting, .displaced:
                guard canReattach else { return park(.closed, perform) }
                discardHeld(perform)
                newAttachment()
                perform(.connect(attachment: attachment, requested))
                enter(.closing, perform)
            case .connecting, .resuming, .connected:
                discardHeld(perform)
                if opened { finishClose(perform) } else { enter(.closing, perform) }
            }
        }
    }

    private mutating func connect(_ perform: (Action) -> Void) {
        newAttachment()
        sent = requested
        if pacer != nil { pacer = GridPacer(size: sent) }
        perform(.connect(attachment: attachment, sent))
        enter(.connecting, full: full, perform)
    }

    /// Brings a shell the server just readied up to date, then lets input through.
    private mutating func activate(_ perform: (Action) -> Void) {
        resizeIfNeeded(perform)
        perform(.report)
        if !command { releaseHeld(perform) }
        enter(.connected, perform)
        // The command waits for the line editor's prompt, since the shell echoes what arrives before it as a stray line.
        if command { wait(2_000, perform) }
    }

    /// Types the client's command, once, then the keys that waited for it.
    private mutating func typeCommand(_ perform: (Action) -> Void) {
        guard command else { return }
        command = false
        perform(.typeCommand)
        releaseHeld(perform)
    }

    /// Starts the client's wait, which ends after `milliseconds` unless something ends it sooner.
    private mutating func wait(_ milliseconds: Int, _ perform: (Action) -> Void) {
        // The event that starts it may have started a rest too, whose timer has the event's number.
        clock &+= 1
        timer = clock
        perform(.schedule(timer: timer, milliseconds: milliseconds))
    }

    private mutating func resizeIfNeeded(_ perform: (Action) -> Void) {
        guard pacer == nil else { return pace(.ask(requested), perform) }
        guard requested != sent else { return }
        sent = requested
        perform(.sendResize(sent))
    }

    /// Hands the pacer `event`, and sends the grid it takes.
    private mutating func pace(_ event: GridPacer.Event, _ perform: (Action) -> Void) {
        _ = pacer?.handle(event, timer: clock) { action in
            switch action {
            case .resize(let size): perform(.sendResize(size))
            case .schedule(let timer, let milliseconds): perform(.schedule(timer: timer, milliseconds: milliseconds))
            }
        }
    }

    private mutating func finishClose(_ perform: (Action) -> Void) {
        perform(.sendExit)
        park(.closed, perform)
    }

    private mutating func releaseHeld(_ perform: (Action) -> Void) {
        if held.count > 0 { perform(.release) }
        held = (0, 0)
    }

    private mutating func discardHeld(_ perform: (Action) -> Void) {
        if held.count > 0 { perform(.discard) }
        held = (0, 0)
    }

    /// Starts a new attachment, so nothing the last socket says afterward counts.
    private mutating func newAttachment() {
        attachment += 1
        opened = false
        catchingUp = false
    }

    /// Lets go of the socket and anything waiting on it, and rests in `next`.
    private mutating func park(_ next: Status, _ perform: (Action) -> Void) {
        if socket { perform(.disconnect) }
        discardHeld(perform)
        newAttachment()
        retryDelay = 250
        enter(next, perform)
    }

    private mutating func enter(_ next: Status, full: Bool = false, _ perform: (Action) -> Void) {
        guard next != status || full != self.full else { return }
        status = next
        self.full = full
        perform(.status(next, full: full))
    }
}
