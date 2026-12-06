import ThrushCore
import ThrushProtocol

// Each TerminalSession drives its state in the same module as the view. Bytes stay with the driver.

@_expose(wasm, "session_new")
func newSession() -> UnsafeMutablePointer<SessionState> {
    let state = UnsafeMutablePointer<SessionState>.allocate(capacity: 1)
    state.initialize(to: SessionState())
    return state
}

@_expose(wasm, "session_dispose")
func disposeSession(handle: UnsafeMutablePointer<SessionState>) { handle.deinitialize(count: 1).deallocate() }

/// Hands the session `event`. The driver collects its actions before performing them.
///
/// | Event | x | y | z |
/// | --- | --- | --- | --- |
/// | 0 show | reclaim | | |
/// | 1 hide | | | |
/// | 2 opened | attachment | | |
/// | 3 ready | attachment | resumed | |
/// | 4 binary | attachment | | |
/// | 5 answer | attachment | columns | rows |
/// | 6 exit | attachment | | |
/// | 7 dropped | attachment | close code | |
/// | 8 malformed | attachment | | |
/// | 9 retry | attachment | | |
/// | 10 input | byte count | typed | |
/// | 11 fit | columns | rows | |
/// | 12 close | can reattach | | |
@_expose(wasm, "session_handle")
func handle(session: UnsafeMutablePointer<SessionState>, event: Int, x: Int, y: Int, z: Int) {
    let event: SessionState.Event = switch event {
    case 0: .show(reclaim: x != 0)
    case 1: .hide
    case 2: .opened(attachment: x)
    case 3: .ready(attachment: x, resumed: y != 0)
    case 4: .binary(attachment: x)
    case 5: .answer(attachment: x, .clamped(columns: y, rows: z))
    case 6: .exit(attachment: x)
    case 7: .dropped(attachment: x, code: y)
    case 8: .malformed(attachment: x)
    case 9: .retry(attachment: x)
    case 10: .input(count: x, typed: y != 0)
    case 11: .fit(.clamped(columns: x, rows: y))
    default: .close(canReattach: x != 0)
    }
    session.pointee.handle(event) { action in
        switch action {
        case .connect(let attachment, let size): perform(0, attachment, size.columns, size.rows)
        case .disconnect: perform(1)
        case .send: perform(2)
        case .hold: perform(3)
        case .drop: perform(4)
        case .release: perform(5)
        case .discard: perform(6)
        case .reset(let size): perform(7, size.columns, size.rows)
        case .startNewShell(let size): perform(8, size.columns, size.rows)
        // A replay's grid has at least two columns, so a write with none isn't a replay.
        case .write(let replay): perform(9, replay?.columns ?? 0, replay?.rows ?? 0)
        case .resizeTerminal(let size): perform(10, size.columns, size.rows)
        case .sendResize(let size): perform(11, size.columns, size.rows)
        case .sendExit: perform(12)
        case .report: perform(13)
        case .wait(let milliseconds, let attachment): perform(14, milliseconds, attachment)
        case .status(let status, let full): perform(15, status.rawValue, full ? 1 : 0)
        }
    }
}

@_extern(wasm, module: "thrush", name: "perform")
private func perform(_ action: Int, _ x: Int = 0, _ y: Int = 0, _ z: Int = 0)
