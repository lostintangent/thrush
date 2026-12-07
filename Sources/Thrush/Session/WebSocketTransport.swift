import Foundation
import ThrushCore
import ThrushProtocol

/// Connects a session to a protocol server over a WebSocket on its session actor. It opens a socket for each
/// attachment, turns each message into an event and writes the session's input and controls in order.
final class WebSocketTransport: SessionActor.Transport {
    /// Opens a socket at a grid.
    typealias Factory = @Sendable (Terminal.Size) throws -> URLSessionWebSocketTask

    private struct ServerControl: Decodable {
        let type: String
        let resumed: Bool?
        let history: Int?
        let cols: Int?
        let rows: Int?
        let status: Int32?
        let signal: Int32?
        let name: String?
    }

    private let makeSocket: Factory
    fileprivate var socket: URLSessionWebSocketTask?
    /// The one read waiting on a socket. A view that shows the session while another view's read still waits shares
    /// it, so each message reaches the session once and the newest view hears it.
    private var pending: (socket: URLSessionWebSocketTask, read: Task<URLSessionWebSocketTask.Message, Error>)?
    private var attachment = 0
    /// Set once the session sends exit, so letting go of the socket waits for that write.
    private var exiting = false

    /// Whether the session names its shell. A shell with no ID ends with its socket, so there's none to come back to.
    let canReattach: Bool

    init(hasID: Bool = true, makeSocket: @escaping Factory) {
        canReattach = hasID
        self.makeSocket = makeSocket
    }

    deinit { socket?.cancel(with: .goingAway, reason: nil) }

    func connect(attachment: Int, at size: Terminal.Size, in session: isolated SessionActor) {
        session.socketAttempts += 1
        self.attachment = attachment
        exiting = false
        let next: URLSessionWebSocketTask
        do { next = try makeSocket(size) } catch {
            session.handle(.dropped(attachment: attachment, code: 1006))
            return
        }
        // A replay of a thousand rows of styled history can exceed URLSession's 1 MiB default.
        next.maximumMessageSize = max(next.maximumMessageSize, 64 * 1024 * 1024)
        socket = next
        next.resume()
        session.handle(.opened(attachment: attachment))
    }

    func disconnect(in session: isolated SessionActor) -> Task<Void, Error>? {
        guard let current = socket else { return nil }
        socket = nil
        // The exit goes out before the socket closes.
        if exiting { return session.orderWrite { _ in current.cancel(with: .normalClosure, reason: nil) } }
        current.cancel(with: .normalClosure, reason: nil)
        return nil
    }

    func write(_ write: SessionActor.Write, in session: isolated SessionActor) -> Task<Void, Error>? {
        guard let current = socket else { return nil }
        let attachment = attachment
        let message: URLSessionWebSocketTask.Message
        switch write {
        case .input(let bytes), .reply(let bytes): message = .data(Data(bytes))
        case .resize(let size): message = .string(#"{"type":"resize","cols":\#(size.columns),"rows":\#(size.rows)}"#)
        case .exit:
            exiting = true
            message = .string(#"{"type":"exit"}"#)
        }
        let isExit = if case .exit = write { true } else { false }
        return session.orderWrite { session in
            // The exit goes out on the socket the session lets go of as it closes.
            guard isExit || session.webSocket?.socket === current else { throw CancellationError() }
            if case .input(let bytes) = write { session.inputTrace?(bytes) }
            do {
                try await current.send(message)
            } catch {
                if let transport = session.webSocket, transport.socket === current {
                    transport.socket = nil
                    current.cancel(with: .normalClosure, reason: nil)
                    session.handle(.dropped(attachment: attachment, code: current.closeCode.rawValue))
                }
                throw error
            }
        }
    }

    func receive(in session: isolated SessionActor) async throws {
        guard let current = socket else { throw SessionActor.TransportError.inactiveTransport }
        let attachment = attachment
        let read: Task<URLSessionWebSocketTask.Message, Error>
        if let pending, pending.socket === current { read = pending.read } else {
            read = Task { try await current.receive() }
            pending = (current, read)
        }
        let result = await read.result
        // Another view's read already handed this message to the session.
        guard pending?.read == read else { return }
        pending = nil
        let message: URLSessionWebSocketTask.Message
        do {
            message = try result.get()
        } catch {
            guard socket === current else { return }
            socket = nil
            current.cancel(with: .normalClosure, reason: nil)
            await session.respond(to: .dropped(attachment: attachment, code: current.closeCode.rawValue))
            return
        }
        guard socket === current else { return }
        guard let event = self.event(for: message, attachment: attachment, in: session) else {
            return await session.publishMetadata()
        }
        // The server broke the protocol, so the session stops rather than repeat the error on another socket.
        if await session.respond(to: event) == .idle { throw SessionActor.TransportError.unexpectedMessage }
    }

    /// The event a message makes, or nil for a control that only changes what the app hears, or that this client
    /// doesn't know, which a newer server may send.
    private func event(for message: URLSessionWebSocketTask.Message, attachment: Int,
                       in session: isolated SessionActor) -> SessionState.Event? {
        switch message {
        case .data(let bytes):
            session.binary = bytes
            return .binary(attachment: attachment)
        case .string(let json):
            guard let control = try? JSONDecoder().decode(ServerControl.self, from: Data(json.utf8)) else { break }
            switch control.type {
            case "ready":
                guard let resumed = control.resumed else { break }
                // A fresh shell runs no program yet, and a resumed one's server says which runs after the replay.
                if !resumed { session.program = nil }
                if let history = control.history {
                    session.serverHistoryLimit = min(max(history, Terminal.historyLimits.lowerBound),
                                                     Terminal.historyLimits.upperBound)
                }
                return .ready(attachment: attachment, resumed: resumed)
            case "resize":
                guard let columns = control.cols, let rows = control.rows, columns > 0, rows > 0 else { break }
                return .answer(attachment: attachment, .init(columns: columns, rows: rows))
            case "program":
                session.program = control.name
                return nil
            case "exit":
                session.exit = control.status.map(TerminalSession.Exit.status) ?? control.signal.map(TerminalSession.Exit.signal)
                return .exit(attachment: attachment)
            default:
                return nil
            }
        @unknown default: break
        }
        return .malformed(attachment: attachment)
    }

    func hide(in session: isolated SessionActor) {
        // The server may have handed the shell to another client without this socket hearing it yet.
        if let current = socket, current.closeCode.rawValue == 4000 {
            socket = nil
            current.cancel(with: .normalClosure, reason: nil)
            session.handle(.dropped(attachment: attachment, code: 4000))
        }
        session.handle(.hide)
    }

    func release(in session: isolated SessionActor) async { hide(in: session) }
}

extension SessionActor {
    /// Opens a WebSocket session for tests and tools that script the server. A sized session shows itself at once.
    nonisolated package init(size: Terminal.Size?, palette: Terminal.Palette = .default,
                             sleepForRetry: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                             makeSocket: @escaping @Sendable (Terminal.Size) throws -> URLSessionWebSocketTask) async {
        self.init(transport: WebSocketTransport(makeSocket: makeSocket), size: size, palette: palette,
                  sleepForRetry: sleepForRetry)
        guard let size else { return }
        await handle(.fit(size))
        await show()
    }

    fileprivate var webSocket: WebSocketTransport? { transport as? WebSocketTransport }
}
