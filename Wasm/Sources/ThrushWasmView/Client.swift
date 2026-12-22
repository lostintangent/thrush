import ThrushCore
import ThrushProtocol

// Each TerminalClient drives its state in the same module as the view. Bytes stay with the driver.

/// Makes a client's state, which has a command to type at its shell's first prompt when `command` is true, and paces
/// the grids it sends when `paces` is, for a program it reaches through the app's PTY.
@_expose(wasm, "client_new")
func newClient(command: Bool, paces: Bool) -> UnsafeMutablePointer<ClientState> {
    let state = UnsafeMutablePointer<ClientState>.allocate(capacity: 1)
    state.initialize(to: ClientState(command: command, paces: paces))
    return state
}

@_expose(wasm, "client_dispose")
func disposeClient(handle: UnsafeMutablePointer<ClientState>) { handle.deinitialize(count: 1).deallocate() }

/// Returns whether the client still has a command to type at its shell's first prompt.
@_expose(wasm, "client_command")
func hasCommand(handle: UnsafeMutablePointer<ClientState>) -> Bool { handle.pointee.command }

/// Hands the client `event`. The driver collects its actions before performing them.
///
/// | Event | x | y | z |
/// | --- | --- | --- | --- |
/// | 0 attach | reclaim | | |
/// | 1 detach | | | |
/// | 2 opened | attachment | | |
/// | 3 ready | attachment | resumed | |
/// | 4 binary | attachment | | |
/// | 5 answer | attachment | columns | rows |
/// | 6 exit | attachment | | |
/// | 7 dropped | attachment | close code | |
/// | 8 malformed | attachment | | |
/// | 9 input | byte count | typed | |
/// | 10 fit | columns | rows | |
/// | 11 close | can reattach | | |
/// | 12 prompted | | | |
/// | 13 expire | timer | terminal | |
@_expose(wasm, "client_handle")
func handle(client: UnsafeMutablePointer<ClientState>, event: Int, x: Int, y: Int, z: Int) {
    let event: ClientState.Event = switch event {
    case 0: .attach(reclaim: x != 0)
    case 1: .detach
    case 2: .opened(attachment: x)
    case 3: .ready(attachment: x, resumed: y != 0)
    case 4: .binary(attachment: x)
    case 5: .answer(attachment: x, .clamped(columns: y, rows: z))
    case 6: .exit(attachment: x)
    case 7: .dropped(attachment: x, code: y)
    case 8: .malformed(attachment: x)
    case 9: .input(count: x, typed: y != 0)
    case 10: .fit(.clamped(columns: x, rows: y))
    case 11: .close(canReattach: x != 0)
    case 12: .prompted
    default: .expire(timer: x, willDraw: keepsPromptRows(handle: y))
    }
    client.pointee.handle(event) { action in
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
        case .typeCommand: perform(14)
        case .status(let status, let full): perform(15, status.rawValue, full ? 1 : 0)
        case .schedule(let timer, let milliseconds): perform(16, timer, milliseconds)
        }
    }
}

@_extern(wasm, module: "thrush", name: "perform")
private func perform(_ action: Int, _ x: Int = 0, _ y: Int = 0, _ z: Int = 0)
