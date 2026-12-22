import ThrushCore

/// Paces the grids a program hears, for a server's shell or a client on the app's PTY, whichever tells the program.
/// It takes a drag's first grid at once, then rests, for 50 ms and until the program writes, but 250 ms at most unless
/// the program is sure to draw, and takes only the newest grid that waited, so a program redraws at most 20 times a
/// second rather than for every frame.
///
/// Its terminal takes each grid with the program. A terminal that took grids its program hadn't heard would wrap the
/// program's redraw for one grid at another, and a shell that moves up by the rows its prompt took would then erase
/// output above it, or leave part of the prompt behind. A PTY tells its program only a grid that changed, so the grid
/// the program has needs nothing, and no rest that would wait for a redraw that never comes.
///
/// Its owner numbers each event's timer, which a rest the event starts goes by, with one its other timers never use.
package struct GridPacer: Sendable {
    package enum Event: Sendable {
        /// Asks for a grid, which it takes at once unless it rests, or else keeps as the newest to take once it has.
        case ask(Terminal.Size)
        /// Takes a grid at once, even while it rests.
        case take(Terminal.Size)
        /// The program wrote, which it does for its grid, as a slow prompt does only once it has drawn.
        case wrote
        /// The timer `timer` ended, while the program `willDraw` for its grid if it hasn't, as a shell at a prompt it
        /// draws again whole will however long the prompt takes.
        case expire(timer: Int, willDraw: Bool = false)
    }

    package enum Action: Equatable, Sendable {
        /// Resizes the PTY, which tells its program the grid, and its terminal with it.
        case resize(Terminal.Size)
        /// Hands back `expire(timer:)` after `milliseconds`.
        case schedule(timer: Int, milliseconds: Int)
    }

    /// The grid the program and its terminal have.
    package private(set) var size: Terminal.Size
    /// The rest it takes after a grid, or nil when it can take one at once.
    private var rest: Rest?
    /// The newest grid that waits for the rest to end.
    private var pending: Terminal.Size?

    private struct Rest: Sendable {
        /// The timer that runs.
        var timer: Int
        /// Whether the program wrote since it took the grid, which a slow prompt does only once it has drawn for it.
        var drawn = false
        /// Whether 50 ms have passed, so the rest ends once the program draws.
        var overdue = false
    }

    /// How long it rests after it takes a grid, in milliseconds.
    package static var resizeInterval: Int { 50 }
    /// How long a rest lasts at most, in milliseconds, while it waits for a program that may never draw for its grid,
    /// as one that's quiet until it ends. A program sure to draw, such as a prompt that reads a repository's status,
    /// has no limit, since a grid taken before it draws would land its redraw at the wrong width.
    package static var drawLimit: Int { 250 }

    package init(size: Terminal.Size) { self.size = size }

    /// Hands it `event`, with `timer` for a rest it starts, and returns the grid it took for an ask, at once or after
    /// waiting, which the one who asked hears as the answer.
    package mutating func handle(_ event: Event, timer: Int, _ perform: (Action) -> Void) -> Terminal.Size? {
        switch event {
        case .ask(let size):
            guard rest == nil else {
                pending = size
                return nil
            }
            take(size, timer: timer, perform)
            return size
        case .take(let size):
            take(size, timer: timer, perform)
        case .wrote:
            rest?.drawn = true
            if rest?.overdue == true { return wake(timer: timer, perform) }
        case .expire(let ended, let willDraw):
            guard let rest, rest.timer == ended else { return nil }
            if rest.drawn || rest.overdue && !willDraw { return wake(timer: timer, perform) }
            // The rest goes on for a program that hasn't drawn for its grid yet, as a slow prompt hasn't, even with no
            // grid waiting, since one that comes before the program draws must wait for that too. One sure to draw rests
            // past the limit, until it writes.
            if !rest.overdue {
                self.rest = Rest(timer: timer, overdue: true)
                perform(.schedule(timer: timer, milliseconds: Self.drawLimit - Self.resizeInterval))
            }
        }
        return nil
    }

    /// Takes `size`, then rests.
    private mutating func take(_ size: Terminal.Size, timer: Int, _ perform: (Action) -> Void) {
        pending = nil
        guard size != self.size else { return }
        self.size = size
        rest = Rest(timer: timer)
        perform(.resize(size))
        perform(.schedule(timer: timer, milliseconds: Self.resizeInterval))
    }

    /// Ends the rest, and takes the grid that waited for it.
    private mutating func wake(timer: Int, _ perform: (Action) -> Void) -> Terminal.Size? {
        rest = nil
        guard let size = pending else { return nil }
        take(size, timer: timer, perform)
        return size
    }
}
