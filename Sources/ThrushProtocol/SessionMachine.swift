import ThrushCore

/// The client's end of the terminal protocol. A driver hands it what happens, one event at a time, and performs the
/// actions it returns in order. It never touches a socket, a timer or a terminal itself, so every platform's session
/// decides the same way.
///
/// Each socket the machine asks for gets a new attachment number, and the machine ignores events from any socket but
/// the current one.
package struct SessionMachine: Sendable {
    package enum State: Sendable {
        /// No view shows the session, so it holds no socket.
        case idle
        /// A socket is open or opening, and the server hasn't said which shell it is.
        case connecting
        /// The server resumed the shell, and its replay is the next binary message.
        case resuming
        /// Input and resizes reach the shell.
        case live
        /// The socket dropped, and the session waits to try again.
        case waiting
        /// Another client took the shell. Only a person's keystroke or click takes it back.
        case displaced
        /// The session asked the server to end the shell and waits for its socket to do it on.
        case closing
        /// The shell ended or the session closed it. The final screen stays.
        case closed
    }

    package enum Event: Sendable {
        /// A view shows the session. `reclaim` is a person's deliberate act, which takes a displaced shell back.
        case show(reclaim: Bool)
        /// No view shows the session any longer.
        case hide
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
        /// The wait before another try ended.
        case retry(attachment: Int)
        /// Input for the program, `count` bytes long. Typed input, a key, text or a paste, waits for a shell while
        /// there's none. Other input, such as a focus report or a click, goes only to a live shell.
        case input(count: Int, typed: Bool)
        /// The view's grid changed.
        case fit(Terminal.Size)
        /// The app ends the shell.
        case close
    }

    package enum Action: Equatable, Sendable {
        /// Opens a socket at `size` for attachment `attachment`.
        case connect(attachment: Int, Terminal.Size)
        /// Opens a socket that asks the server to end the shell without starting one. It carries a size too, so a
        /// server that predates the request attaches as usual and the exit control ends the shell.
        case exitShell(attachment: Int, Terminal.Size)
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
        /// Readies the terminal at `size` for the replay the next binary message holds.
        case prepareReplay(Terminal.Size)
        /// Writes the binary message to the terminal, and its reply to the socket when `reply`.
        case write(reply: Bool)
        /// Resizes the terminal, at this point in the output.
        case resizeTerminal(Terminal.Size)
        /// Sends the resize control.
        case sendResize(Terminal.Size)
        /// Sends the exit control.
        case sendExit
        /// Sends the focus and appearance reports the program asked for.
        case report
        /// Hands back `retry(attachment:)` after `milliseconds`.
        case wait(milliseconds: Int, attachment: Int)
        /// The session's state changed.
        case state(State)
    }

    package private(set) var state = State.idle
    private var attachment = 0
    /// Whether the machine holds a socket, open or opening.
    private var socket = false
    private var opened = false
    /// The grid the view wants.
    private var requested = Terminal.Size(columns: 80, rows: 24)
    /// The grid the server last heard, in the socket's URL or a resize.
    private var sent = Terminal.Size(columns: 80, rows: 24)
    /// The grid the terminal has, which changes only where the server's output says so.
    private var applied = Terminal.Size(columns: 80, rows: 24)
    /// A replay the server announced, after a resumed ready on a new socket or on a live one that fell behind.
    private var replay = Replay.none
    private var hasSeenReady = false
    private var held = (count: 0, bytes: 0)
    private var retryDelay = 250

    private enum Replay { case none, resumed, live }

    package init() {}

    package mutating func handle(_ event: Event, _ perform: (Action) -> Void) {
        switch event {
        case .show(let reclaim):
            if state == .idle || (state == .displaced && reclaim) { connect(perform) }
        case .hide:
            if state != .displaced && state != .closing && state != .closed { park(.idle, perform) }
        case .opened(let a):
            guard a == attachment else { return }
            opened = true
            if state == .closing { finishClose(perform) }
        case .ready(let a, let resumed):
            guard a == attachment else { return }
            switch state {
            case .connecting:
                // A fresh ready after the session has seen one means the server replaced a shell that ended.
                let replaced = hasSeenReady && !resumed
                hasSeenReady = true
                retryDelay = 250
                if resumed {
                    replay = .resumed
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
            case .live where resumed && replay == .none:
                // The server is catching this socket up after it fell behind.
                replay = .live
            case .closing: break
            default: park(.idle, perform)
            }
        case .binary(let a):
            guard a == attachment else { return }
            guard state == .resuming || state == .live || state == .closing else { return park(.idle, perform) }
            switch replay {
            case .resumed:
                applied = sent
                perform(.prepareReplay(sent))
            case .live: perform(.prepareReplay(applied))
            case .none: break
            }
            let caughtUp = replay == .live
            replay = .none
            perform(.write(reply: state != .closing))
            if state == .resuming { activate(perform) } else if caughtUp && state == .live { resizeIfNeeded(perform) }
        case .answer(let a, let size):
            guard a == attachment else { return }
            guard state == .live || state == .closing else { return park(.idle, perform) }
            applied = size.clamped
            perform(.resizeTerminal(applied))
        case .exit(let a):
            if a == attachment { park(.closed, perform) }
        case .dropped(let a, let code):
            guard a == attachment else { return }
            socket = false
            switch state {
            case .closing: park(.closed, perform)
            case .connecting, .resuming, .live:
                // Nothing the dropped socket says afterward counts.
                attachment += 1
                opened = false
                replay = .none
                // 4000 means another client took the shell.
                if code == 4000 {
                    discardHeld(perform)
                    retryDelay = 250
                    enter(.displaced, perform)
                } else {
                    perform(.wait(milliseconds: retryDelay, attachment: attachment))
                    retryDelay = min(retryDelay * 2, 4_000)
                    enter(.waiting, perform)
                }
            default: break
            }
        case .malformed(let a):
            guard a == attachment, state != .closed else { return }
            park(state == .closing ? .closed : .idle, perform)
        case .retry(let a):
            if a == attachment && state == .waiting { connect(perform) }
        case .input(let count, let typed):
            if state == .live { return perform(.send) }
            guard typed, state != .idle, state != .closing, state != .closed,
                  held.count < 256, count <= 65_536 - held.bytes else { return perform(.drop) }
            held = (held.count + 1, held.bytes + count)
            perform(.hold)
            // A keystroke takes a displaced shell back, and skips the wait before another try.
            if state == .displaced || state == .waiting { connect(perform) }
        case .fit(let size):
            requested = size.clamped
            if state == .live && replay == .none { resizeIfNeeded(perform) }
        case .close:
            switch state {
            case .closing, .closed: return
            case .idle, .waiting, .displaced:
                discardHeld(perform)
                attachment += 1
                socket = true
                opened = false
                perform(.exitShell(attachment: attachment, requested))
                enter(.closing, perform)
            case .connecting, .resuming, .live:
                discardHeld(perform)
                if opened { finishClose(perform) } else { enter(.closing, perform) }
            }
        }
    }

    private mutating func connect(_ perform: (Action) -> Void) {
        attachment += 1
        socket = true
        opened = false
        replay = .none
        sent = requested
        perform(.connect(attachment: attachment, sent))
        enter(.connecting, perform)
    }

    /// Brings a shell the server just readied up to date, then lets input through.
    private mutating func activate(_ perform: (Action) -> Void) {
        resizeIfNeeded(perform)
        perform(.report)
        if held.count > 0 { perform(.release) }
        held = (0, 0)
        enter(.live, perform)
    }

    private mutating func resizeIfNeeded(_ perform: (Action) -> Void) {
        guard requested != sent else { return }
        sent = requested
        perform(.sendResize(sent))
    }

    private mutating func finishClose(_ perform: (Action) -> Void) {
        perform(.sendExit)
        park(.closed, perform)
    }

    private mutating func discardHeld(_ perform: (Action) -> Void) {
        if held.count > 0 { perform(.discard) }
        held = (0, 0)
    }

    /// Lets go of the socket and anything waiting on it, and rests in `next`.
    private mutating func park(_ next: State, _ perform: (Action) -> Void) {
        if socket { perform(.disconnect) }
        discardHeld(perform)
        attachment += 1
        socket = false
        opened = false
        replay = .none
        retryDelay = 250
        enter(next, perform)
    }

    private mutating func enter(_ next: State, _ perform: (Action) -> Void) {
        guard next != state else { return }
        state = next
        perform(.state(next))
    }
}
