import ThrushCore
import ThrushProtocol

// thrush/core's TerminalServer drives one ServerState in its own instance of this module, so the module keeps that one
// value and needs no handles. Events and actions cross as small integers, and bytes and strings never cross. The
// driver numbers its sockets and shells, keeps each message and output, and an action says what to do with it.

nonisolated(unsafe) private var state = ServerState<Int>(idleTimeout: 5 * 60_000, limit: 16)

/// Starts the server over, with its idle timeout in milliseconds and how many shells it keeps.
@_expose(wasm, "start")
func start(idleTimeout: Int, limit: Int) {
    state = ServerState(idleTimeout: idleTimeout, limit: limit)
}

/// Hands the server `event` with its numbers, as the driver numbers them, and calls `perform` for each action it
/// decides on, in order.
///
/// | Event | x | y | z | w |
/// | --- | --- | --- | --- | --- |
/// | 0 attach | attachment | shell | columns | rows |
/// | 1 binary | attachment | | | |
/// | 2 resize | attachment | columns | rows | |
/// | 3 exit | attachment | | | |
/// | 4 malformed | attachment | | | |
/// | 5 detach | attachment | | | |
/// | 6 drained | attachment | | | |
/// | 7 output | shell | queued bytes | | |
/// | 8 finished | shell | | | |
/// | 9 expire | shell | timer | | |
/// | 10 attach with no ID | attachment | shell | columns | rows |
@_expose(wasm, "handle")
func handle(event: Int, x: Int, y: Int, z: Int, w: Int) {
    let event: ServerState<Int>.Event = switch event {
    case 0: .attach(x, y, .clamped(columns: z, rows: w))
    case 1: .binary(x)
    case 2: .resize(x, .clamped(columns: y, rows: z))
    case 3: .exit(x)
    case 4: .malformed(x)
    case 5: .detach(x)
    case 6: .drained(x)
    case 7: .output(x, queued: y)
    case 8: .finished(x)
    case 9: .expire(x, timer: y)
    default: .attach(x, y, .clamped(columns: z, rows: w), endsWithSocket: true)
    }
    state.handle(event) { action in
        switch action {
        case .spawn(let shell, let size): perform(0, shell, size.columns, size.rows)
        case .kill(let shell): perform(1, shell)
        case .forward(let shell): perform(2, shell)
        case .resizeTerminal(let shell, let size): perform(3, shell, size.columns, size.rows)
        case .write(let shell, let reply): perform(4, shell, reply ? 1 : 0)
        case .send(let attachment): perform(5, attachment)
        case .ready(let attachment, let resumed): perform(6, attachment, resumed ? 1 : 0)
        case .replay(let attachment, let shell): perform(7, attachment, shell)
        case .answer(let attachment, let size): perform(8, attachment, size.columns, size.rows)
        case .sendExit(let attachment): perform(9, attachment)
        case .close(let attachment, let code): perform(10, attachment, code)
        case .schedule(let shell, let timer, let milliseconds): perform(11, shell, timer, milliseconds)
        case .resizePTY(let shell, let size): perform(12, shell, size.columns, size.rows)
        }
    }
}

/// The socket attached to a shell, or -1 when none is, so the driver can tell how much it has queued.
@_expose(wasm, "attachment")
func attachment(of shell: Int) -> Int {
    state.attachment(of: shell) ?? -1
}

/// Hands the driver an action, numbered as Wasm/src/server.ts lists them, with its numbers.
@_extern(wasm, module: "thrush", name: "perform")
private func perform(_ action: Int, _ x: Int = 0, _ y: Int = 0, _ z: Int = 0)
