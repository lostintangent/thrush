import ThrushCore

/// The server's end of the terminal protocol, for every shell a server keeps. A driver hands it what its sockets,
/// shells and timers do, one event at a time, and performs the actions it returns in order. It never touches a
/// socket, a PTY, a timer or a terminal itself, so every server that keeps shells decides the same way.
///
/// Attachments are the driver's numbers for its sockets, and `ID` is the app's name for a shell.
package struct HostState<ID: Equatable & Sendable>: Sendable {
    package enum Event: Sendable {
        /// A socket asks for the shell `ID` at a size.
        case attach(Int, ID, Terminal.Size)
        /// A socket asks to end the shell `ID`, without starting one.
        case end(Int, ID)
        /// A binary message, which the driver keeps until an action says what to do with it.
        case binary(Int)
        case resize(Int, Terminal.Size)
        case exit(Int)
        /// The socket sent something the protocol doesn't allow.
        case malformed(Int)
        /// The socket closed.
        case detach(Int)
        /// The socket sent everything it had queued.
        case drained(Int)
        /// The shell wrote output, while its socket has `queued` bytes waiting.
        case output(ID, queued: Int)
        /// The shell's program ended by itself.
        case finished(ID)
        /// The orphan timer `timer` ended.
        case expire(ID, timer: Int)
    }

    package enum Action: Equatable, Sendable {
        /// Starts a shell at a size, with a terminal for its replay.
        case spawn(ID, Terminal.Size)
        case kill(ID)
        /// Writes the binary message to the shell's PTY.
        case forward(ID)
        /// Resizes the shell's PTY and its terminal.
        case resize(ID, Terminal.Size)
        /// Writes the output to the shell's terminal, and the terminal's reply to the PTY when `reply`.
        case write(ID, reply: Bool)
        /// Sends the output to the socket.
        case send(Int)
        case ready(Int, resumed: Bool)
        /// Sends the shell terminal's replay to the socket.
        case replay(Int, ID)
        /// Sends the socket the size its resize came to.
        case answer(Int, Terminal.Size)
        case sendExit(Int)
        case close(Int, code: Int)
        /// Hands back `expire(ID, timer:)` after `milliseconds`.
        case schedule(ID, timer: Int, milliseconds: Int)
    }

    private struct Shell: Sendable {
        let id: ID
        var attachment: Int?
        /// Whether its socket missed output, which a replay catches it up on.
        var behind = false
        /// The orphan timer that counts, so an earlier one's end does nothing.
        var timer = 0
        /// Whether it wrote output since its orphan timer began.
        var stirred = false
        /// When it last had a socket or wrote output, on the host's own clock.
        var idleSince = 0
    }

    /// How long a shell no socket shows lives on once it stops writing, in milliseconds.
    package let orphanWindow: Int
    /// How many shells the server keeps. A new one past that ends the detached shell idle longest, or is turned away
    /// when every shell has a socket.
    package let limit: Int
    /// How many bytes a socket can have queued before it misses output.
    package static var backlog: Int { 1_048_576 }
    /// A server keeps a handful of shells, so finding one is a walk along them.
    private var shells: [Shell] = []
    /// Counts events, to tell which detached shell has been idle longest.
    private var clock = 0

    package init(orphanWindow: Int, limit: Int) {
        self.orphanWindow = orphanWindow
        self.limit = limit
    }

    package mutating func handle(_ event: Event, _ perform: (Action) -> Void) {
        clock += 1
        switch event {
        case .attach(let a, let id, let size):
            let size = size.clamped
            if let i = index(of: id) {
                shells[i].timer += 1
                // 4000 tells the socket another client took the shell.
                if let old = shells[i].attachment { perform(.close(old, code: 4000)) }
                shells[i].attachment = a
                perform(.resize(id, size))
                restore(i, perform)
            } else {
                if shells.count >= limit {
                    var idlest: Int?
                    for i in shells.indices where shells[i].attachment == nil {
                        if idlest.map({ shells[i].idleSince < shells[$0].idleSince }) ?? true { idlest = i }
                    }
                    // 4001 tells the socket every shell has a client, so it tries again later.
                    guard let idlest else { return perform(.close(a, code: 4001)) }
                    end(idlest, kill: true, announce: false, perform)
                }
                shells.append(Shell(id: id, attachment: a))
                perform(.spawn(id, size))
                perform(.ready(a, resumed: false))
            }
        case .end(let a, let id):
            if let i = index(of: id) { end(i, kill: true, announce: true, perform) }
            perform(.close(a, code: 1000))
        case .binary(let a):
            if let i = owner(a) { perform(.forward(shells[i].id)) }
        case .resize(let a, let size):
            guard let i = owner(a) else { return }
            let size = size.clamped
            perform(.resize(shells[i].id, size))
            // The answer keeps its place in the output, even while the socket misses live output.
            perform(.answer(a, size))
        case .exit(let a):
            if let i = owner(a) { end(i, kill: true, announce: false, perform) }
        case .malformed(let a):
            perform(.close(a, code: 1002))
        case .detach(let a):
            guard let i = owner(a) else { return }
            shells[i].attachment = nil
            shells[i].stirred = false
            shells[i].idleSince = clock
            shells[i].timer += 1
            perform(.schedule(shells[i].id, timer: shells[i].timer, milliseconds: orphanWindow))
        case .drained(let a):
            if let i = owner(a), shells[i].behind { restore(i, perform) }
        case .output(let id, let queued):
            guard let i = index(of: id) else { return }
            if let a = shells[i].attachment, !shells[i].behind, queued < Self.backlog {
                perform(.write(id, reply: false))
                perform(.send(a))
                return
            }
            if shells[i].attachment == nil {
                shells[i].stirred = true
                shells[i].idleSince = clock
            } else {
                shells[i].behind = true
            }
            // With no socket hearing the output, the shell hears its terminal's reply instead.
            perform(.write(id, reply: true))
        case .finished(let id):
            if let i = index(of: id) { end(i, kill: false, announce: true, perform) }
        case .expire(let id, let timer):
            guard let i = index(of: id), shells[i].timer == timer, shells[i].attachment == nil else { return }
            guard shells[i].stirred else { return end(i, kill: true, announce: false, perform) }
            // A shell that wrote output during the window gets another, until a whole window passes quietly.
            shells[i].stirred = false
            shells[i].timer += 1
            perform(.schedule(id, timer: shells[i].timer, milliseconds: orphanWindow))
        }
    }

    /// The socket attached to a shell, so a driver can tell how much it has queued.
    package func attachment(of id: ID) -> Int? {
        index(of: id).flatMap { shells[$0].attachment }
    }

    private func index(of id: ID) -> Int? { shells.firstIndex { $0.id == id } }

    private func owner(_ a: Int) -> Int? { shells.firstIndex { $0.attachment == a } }

    /// Catches the shell's socket up with a resumed ready and a replay.
    private mutating func restore(_ i: Int, _ perform: (Action) -> Void) {
        guard let a = shells[i].attachment else { return }
        shells[i].behind = false
        perform(.ready(a, resumed: true))
        perform(.replay(a, shells[i].id))
    }

    /// Forgets a shell. A socket still attached hears exit when `announce`, caught up first so it shows the final
    /// screen, and then closes. The shell is killed last, unless its program already ended, so its terminal is there
    /// for the replay.
    private mutating func end(_ i: Int, kill: Bool, announce: Bool, _ perform: (Action) -> Void) {
        let shell = shells.remove(at: i)
        if let a = shell.attachment {
            if announce {
                if shell.behind {
                    perform(.ready(a, resumed: true))
                    perform(.replay(a, shell.id))
                }
                perform(.sendExit(a))
            }
            perform(.close(a, code: 1000))
        }
        if kill { perform(.kill(shell.id)) }
    }
}
