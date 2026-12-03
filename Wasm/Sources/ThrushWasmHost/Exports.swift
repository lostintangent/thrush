import ThrushCore
import ThrushProtocol

// thrush/core's TerminalHost drives one HostState in its own instance of this module, so the module keeps that one
// value and needs no handles. Events and actions cross as small integers, and bytes and strings never cross. The
// driver numbers its sockets and shells, keeps each message and output, and an action says what to do with it.

nonisolated(unsafe) private var state = HostState<Int>(orphanWindow: 30_000, limit: 16)

/// Starts the host over, with its orphan window in milliseconds and how many shells it keeps.
@_expose(wasm, "start")
func start(orphanWindow: Int32, limit: Int32) {
    state = HostState(orphanWindow: Int(orphanWindow), limit: Int(limit))
}

/// Hands the host `event` with its numbers, as the driver numbers them, and calls `perform` for each action it
/// decides on, in order.
///
/// | Event | x | y | z | w |
/// | --- | --- | --- | --- | --- |
/// | 0 attach | attachment | shell | columns | rows |
/// | 1 end | attachment | shell | | |
/// | 2 binary | attachment | | | |
/// | 3 resize | attachment | columns | rows | |
/// | 4 exit | attachment | | | |
/// | 5 malformed | attachment | | | |
/// | 6 detach | attachment | | | |
/// | 7 drained | attachment | | | |
/// | 8 output | shell | queued bytes | | |
/// | 9 finished | shell | | | |
/// | 10 expire | shell | timer | | |
@_expose(wasm, "handle")
func handle(event: Int32, x: Int32, y: Int32, z: Int32, w: Int32) {
    let (x, y, z, w) = (Int(x), Int(y), Int(z), Int(w))
    let event: HostState<Int>.Event = switch event {
    case 0: .attach(x, y, .init(columns: z, rows: w))
    case 1: .end(x, y)
    case 2: .binary(x)
    case 3: .resize(x, .init(columns: y, rows: z))
    case 4: .exit(x)
    case 5: .malformed(x)
    case 6: .detach(x)
    case 7: .drained(x)
    case 8: .output(x, queued: y)
    case 9: .finished(x)
    default: .expire(x, timer: y)
    }
    state.handle(event) { action in
        switch action {
        case .spawn(let shell, let size): perform(0, shell, size.columns, size.rows)
        case .kill(let shell): perform(1, shell)
        case .forward(let shell): perform(2, shell)
        case .resize(let shell, let size): perform(3, shell, size.columns, size.rows)
        case .write(let shell, let reply): perform(4, shell, reply ? 1 : 0)
        case .send(let attachment): perform(5, attachment)
        case .ready(let attachment, let resumed): perform(6, attachment, resumed ? 1 : 0)
        case .replay(let attachment, let shell): perform(7, attachment, shell)
        case .answer(let attachment, let size): perform(8, attachment, size.columns, size.rows)
        case .sendExit(let attachment): perform(9, attachment)
        case .close(let attachment, let code): perform(10, attachment, code)
        case .schedule(let shell, let timer, let milliseconds): perform(11, shell, timer, milliseconds)
        }
    }
}

/// The socket attached to a shell, or -1 when none is, so the driver can tell how much it has queued.
@_expose(wasm, "attachment")
func attachment(of shell: Int32) -> Int32 {
    Int32(state.attachment(of: Int(shell)) ?? -1)
}

/// Hands the driver an action, numbered as Wasm/src/host.ts lists them, with its numbers.
private func perform(_ action: Int, _ x: Int = 0, _ y: Int = 0, _ z: Int = 0) {
    performAction(Int32(action), Int32(x), Int32(y), Int32(z))
}

@_extern(wasm, module: "thrush", name: "perform")
private func performAction(_ action: Int32, _ x: Int32, _ y: Int32, _ z: Int32)
