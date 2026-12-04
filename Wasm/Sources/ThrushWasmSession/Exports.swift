import ThrushCore
import ThrushProtocol

// The browser's TerminalSession drives one SessionState in its own instance of this module, so the module keeps that
// one value and needs no handles. Events and actions cross as small integers, and bytes and strings never cross.
// The driver keeps each message and input, and an action says what to do with it.

nonisolated(unsafe) private var state = SessionState()

/// Hands the session `event` with its numbers, as the driver numbers them, and calls `perform` for each action it
/// decides on, in order.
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
/// | 12 close | | | |
@_expose(wasm, "handle")
func handle(event: Int32, x: Int32, y: Int32, z: Int32) {
    let (x, y, z) = (Int(x), Int(y), Int(z))
    let event: SessionState.Event = switch event {
    case 0: .show(reclaim: x != 0)
    case 1: .hide
    case 2: .opened(attachment: x)
    case 3: .ready(attachment: x, resumed: y != 0)
    case 4: .binary(attachment: x)
    case 5: .answer(attachment: x, .init(columns: y, rows: z))
    case 6: .exit(attachment: x)
    case 7: .dropped(attachment: x, code: y)
    case 8: .malformed(attachment: x)
    case 9: .retry(attachment: x)
    case 10: .input(count: x, typed: y != 0)
    case 11: .fit(.init(columns: x, rows: y))
    default: .close
    }
    state.handle(event) { action in
        switch action {
        case .connect(let attachment, let size): perform(0, attachment, size.columns, size.rows)
        case .exitShell(let attachment, let size): perform(1, attachment, size.columns, size.rows)
        case .disconnect: perform(2)
        case .send: perform(3)
        case .hold: perform(4)
        case .drop: perform(5)
        case .release: perform(6)
        case .discard: perform(7)
        case .reset(let size): perform(8, size.columns, size.rows)
        case .startNewShell(let size): perform(9, size.columns, size.rows)
        case .prepareReplay(let size): perform(10, size.columns, size.rows)
        case .write: perform(11)
        case .resizeTerminal(let size): perform(12, size.columns, size.rows)
        case .sendResize(let size): perform(13, size.columns, size.rows)
        case .sendExit: perform(14)
        case .report: perform(15)
        case .wait(let milliseconds, let attachment): perform(16, milliseconds, attachment)
        case .status(let status, let full):
            let code = switch status {
            case .idle: 0
            case .connecting: 1
            case .resuming: 2
            case .connected: 3
            case .waiting: 4
            case .displaced: 5
            case .closing: 6
            case .closed: 7
            }
            perform(17, code, full ? 1 : 0)
        }
    }
}

/// Hands the driver an action, numbered as Wasm/src/session.ts lists them, with its numbers.
private func perform(_ action: Int, _ x: Int = 0, _ y: Int = 0, _ z: Int = 0) {
    performAction(Int32(action), Int32(x), Int32(y), Int32(z))
}

@_extern(wasm, module: "thrush", name: "perform")
private func performAction(_ action: Int32, _ x: Int32, _ y: Int32, _ z: Int32)
