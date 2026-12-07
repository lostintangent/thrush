import ThrushCore

/// The server's end of the terminal protocol, for every shell a server keeps. A driver hands it what its sockets,
/// shells and timers do, one event at a time, and performs the actions it returns in order. It never touches a
/// socket, a PTY, a timer or a terminal itself, so every server that keeps shells decides the same way.
///
/// Attachments are the driver's numbers for its sockets, and `ID` is the app's name for a shell. A socket with no ID
/// gets its own shell, under an ID of the driver's that no app's ID can match.
package struct ServerState<ID: Equatable & Sendable>: Sendable {
    package enum Event: Sendable {
        /// A socket asks for the shell `ID` at a size. A socket with no ID asks for a shell that `endsWithSocket`.
        case attach(Int, ID, Terminal.Size, endsWithSocket: Bool = false)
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
        /// The shell started a program in its foreground, or is back at its prompt when not `running`.
        case program(ID, running: Bool)
        /// The timer `timer` ended.
        case expire(ID, timer: Int)
    }

    package enum Action: Equatable, Sendable {
        /// Starts a shell at a size, with a terminal for its replay.
        case spawn(ID, Terminal.Size)
        case kill(ID)
        /// Writes the binary message to the shell's PTY.
        case forward(ID)
        /// Resizes the shell's PTY, which tells its program the grid, and its terminal with it, so the program's next
        /// output lands on the grid it drew for.
        case resize(ID, Terminal.Size)
        /// Writes the output to the shell's terminal, and the terminal's reply to the PTY when `reply`.
        case write(ID, reply: Bool)
        /// Sends the output to the socket.
        case send(Int)
        case ready(Int, resumed: Bool)
        /// Sends the shell terminal's replay to the socket.
        case replay(Int, ID)
        /// Sends the socket the grid its shell took.
        case answer(Int, Terminal.Size)
        case sendExit(Int)
        case close(Int, code: Int)
        /// Hands back `expire(ID, timer:)` after `milliseconds`. A shell can have more than one timer running, so a new
        /// one never cancels another.
        case schedule(ID, timer: Int, milliseconds: Int)
    }

    private struct Shell: Sendable {
        let id: ID
        /// The grid its PTY and terminal have.
        var size: Terminal.Size
        var attachment: Int?
        /// Whether it ends when its socket closes, since no other socket can name it.
        var endsWithSocket = false
        /// Whether its socket missed output, which a replay catches it up on.
        var behind = false
        /// When the idle timeout that counts began, so an earlier one's end does nothing.
        var timer = 0
        /// When it last had a socket or wrote output.
        var idleSince = 0
        /// Whether a program runs in its foreground, which a new shell never ends.
        var running = false
        /// The timer that runs while it rests after taking a grid, or nil when it can take one at once.
        var resting: Int?
        /// The newest grid it waits to take once it rests.
        var pending: Terminal.Size?
        /// Whether its program wrote since it took a grid, which a slow prompt does only once it has drawn for it.
        var drawn = false
        /// Whether it has rested, and its pending grid waits only for the program to draw.
        var rested = false
    }

    /// How long a shell no socket shows lives on once it writes nothing, in milliseconds, or nil to keep it until it
    /// ends. A shell with a socket never times out.
    package let idleTimeout: Int?
    /// How many shells the server keeps. A new one past that ends the detached shell idle longest at its prompt, or is
    /// turned away when every shell has a socket or a running program.
    package let limit: Int
    /// How many bytes a socket can have queued before it misses output.
    package static var backlog: Int { 1_048_576 }
    /// How long a shell rests after it takes a grid, in milliseconds. A drag's first grid reaches it at once, and then
    /// only the newest each time it rests, so a program redraws at most 20 times a second rather than for every frame.
    package static var resizeInterval: Int { 50 }
    /// How long a shell's rest lasts at most, in milliseconds, while a grid waits for its program to draw for the last.
    /// A prompt that reads a repository's status can take longer to draw than the rest.
    package static var drawLimit: Int { 250 }
    /// A server keeps a handful of shells, so finding one is a walk along them.
    private var shells: [Shell] = []
    /// Counts events, to tell when a shell went idle and which of its timers counts, since no two start in one event.
    /// It wraps rather than overflow, as it can after 2^31 events where `Int` has 32 bits, so compare two times only by
    /// their difference.
    private var clock = 0

    package init(idleTimeout: Int?, limit: Int) {
        self.idleTimeout = idleTimeout
        self.limit = limit
    }

    package mutating func handle(_ event: Event, _ perform: (Action) -> Void) {
        clock &+= 1
        switch event {
        case .attach(let a, let id, let size, let endsWithSocket):
            let size = size.clamped
            if let i = index(of: id) {
                // 4000 tells the socket another client took the shell.
                if let old = shells[i].attachment { perform(.close(old, code: 4000)) }
                shells[i].attachment = a
                // The replay is drawn at the socket's grid, so the shell takes it even while it rests.
                take(i, size, perform)
                restore(i, a, perform)
            } else {
                if shells.count >= limit {
                    var idlest: Int?
                    for i in shells.indices where shells[i].attachment == nil && !shells[i].running {
                        if idlest.map({ shells[i].idleSince &- shells[$0].idleSince < 0 }) ?? true { idlest = i }
                    }
                    // 4001 tells the socket every shell is in use, so it tries again later.
                    guard let idlest else { return perform(.close(a, code: 4001)) }
                    end(idlest, perform)
                }
                shells.append(Shell(id: id, size: size, attachment: a, endsWithSocket: endsWithSocket))
                perform(.spawn(id, size))
                perform(.ready(a, resumed: false))
            }
        case .binary(let a):
            if let i = owner(a) { perform(.forward(shells[i].id)) }
        case .resize(let a, let size):
            guard let i = owner(a) else { return }
            let size = size.clamped
            guard shells[i].resting == nil else { return shells[i].pending = size }
            take(i, size, perform)
            // The answer keeps its place in the output, even while the socket misses live output.
            perform(.answer(a, size))
        case .exit(let a):
            if let i = owner(a) { end(i, perform) }
        case .malformed(let a):
            perform(.close(a, code: 1002))
        case .detach(let a):
            guard let i = owner(a) else { return }
            shells[i].attachment = nil
            guard !shells[i].endsWithSocket else { return end(i, perform) }
            shells[i].idleSince = clock
            shells[i].timer = clock
            if let idleTimeout { perform(.schedule(shells[i].id, timer: clock, milliseconds: idleTimeout)) }
        case .drained(let a):
            if let i = owner(a), shells[i].behind { restore(i, a, perform) }
        case .output(let id, let queued):
            guard let i = index(of: id) else { return }
            if let a = shells[i].attachment, !shells[i].behind, queued < Self.backlog {
                perform(.write(id, reply: false))
                perform(.send(a))
            } else {
                if shells[i].attachment == nil {
                    shells[i].idleSince = clock
                } else {
                    shells[i].behind = true
                }
                // With no socket hearing the output, the shell hears its terminal's reply instead.
                perform(.write(id, reply: true))
            }
            // The program drew for its grid, so a grid that waits only for that comes after this output.
            shells[i].drawn = true
            if shells[i].rested { wake(i, perform) }
        case .finished(let id):
            if let i = index(of: id) { end(i, finished: true, perform) }
        case .program(let id, let running):
            if let i = index(of: id) { shells[i].running = running }
        case .expire(let id, let timer):
            guard let i = index(of: id) else { return }
            if shells[i].resting == timer {
                guard shells[i].pending == nil || shells[i].drawn || shells[i].rested else {
                    // A grid waits on for a program that hasn't drawn for the last yet, as a slow prompt hasn't.
                    shells[i].rested = true
                    shells[i].resting = clock
                    return perform(.schedule(id, timer: clock, milliseconds: Self.drawLimit - Self.resizeInterval))
                }
                return wake(i, perform)
            }
            guard let idleTimeout, shells[i].timer == timer, shells[i].attachment == nil else { return }
            // A shell that wrote output during the timeout gets another, until a whole idle timeout passes quietly.
            guard shells[i].idleSince &- timer > 0 else { return end(i, perform) }
            shells[i].timer = clock
            perform(.schedule(id, timer: clock, milliseconds: idleTimeout))
        }
    }

    /// The socket attached to a shell, so a driver can tell how much it has queued.
    package func attachment(of id: ID) -> Int? {
        index(of: id).flatMap { shells[$0].attachment }
    }

    private func index(of id: ID) -> Int? { shells.firstIndex { $0.id == id } }

    private func owner(_ a: Int) -> Int? { shells.firstIndex { $0.attachment == a } }

    /// Resizes the shell's PTY and terminal together, then rests. A terminal that took grids its program hadn't heard
    /// would wrap the program's redraw for one grid at another, and a shell that moves up by the rows its prompt took
    /// would then erase output above it, or leave part of the prompt behind. A PTY tells its program only a grid that
    /// changed, so the grid the shell has needs nothing, and no rest that would wait for a redraw that never comes.
    private mutating func take(_ i: Int, _ size: Terminal.Size, _ perform: (Action) -> Void) {
        shells[i].pending = nil
        guard size != shells[i].size else { return }
        shells[i].size = size
        shells[i].resting = clock
        shells[i].drawn = false
        shells[i].rested = false
        perform(.resize(shells[i].id, size))
        perform(.schedule(shells[i].id, timer: clock, milliseconds: Self.resizeInterval))
    }

    /// Ends a shell's rest, and takes the grid that waited for it.
    private mutating func wake(_ i: Int, _ perform: (Action) -> Void) {
        shells[i].resting = nil
        shells[i].rested = false
        guard let size = shells[i].pending else { return }
        take(i, size, perform)
        if let a = shells[i].attachment { perform(.answer(a, size)) }
    }

    /// Catches up `a`, the shell's socket, with a resumed ready and a replay.
    private mutating func restore(_ i: Int, _ a: Int, _ perform: (Action) -> Void) {
        shells[i].behind = false
        perform(.ready(a, resumed: true))
        perform(.replay(a, shells[i].id))
    }

    /// Forgets a shell, and closes a socket still attached. When its program `finished` by itself, the socket hears
    /// exit first, caught up so it shows the final screen. Otherwise the shell is killed last.
    private mutating func end(_ i: Int, finished: Bool = false, _ perform: (Action) -> Void) {
        if finished, let a = shells[i].attachment, shells[i].behind { restore(i, a, perform) }
        let shell = shells.remove(at: i)
        if let a = shell.attachment {
            if finished { perform(.sendExit(a)) }
            perform(.close(a, code: 1000))
        }
        if !finished { perform(.kill(shell.id)) }
    }
}
