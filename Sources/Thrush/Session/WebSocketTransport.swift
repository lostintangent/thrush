import Foundation
import ThrushCore
import ThrushProtocol

/// Connects a session to a protocol server over a WebSocket on its session actor. It opens a socket for each
/// attachment, turns each message into an event and writes the session's input and controls in order.
final class WebSocketTransport: SessionActor.Transport {
    /// Opens a socket at a grid.
    typealias Factory = @Sendable (Terminal.Size) throws -> URLSessionWebSocketTask

    private struct ServerControl: Decodable {
        enum Kind: String, Decodable { case ready, resize, exit }
        let type: Kind
        let resumed: Bool?
        let cols: Int?
        let rows: Int?
    }

    private let makeSocket: Factory
    fileprivate var socket: URLSessionWebSocketTask?
    private var attachment = 0
    /// The socket's place among the session's attempts, which a trace reports.
    private var number = 0
    /// Set once the session sends exit, so letting go of the socket waits for that write.
    private var exiting = false

    /// Whether the session names its shell. A shell with no ID ends with its socket, so there's none to come back to.
    private let hasID: Bool

    init(hasID: Bool = true, makeSocket: @escaping Factory) {
        self.hasID = hasID
        self.makeSocket = makeSocket
    }

    deinit { socket?.cancel(with: .goingAway, reason: nil) }

    /// A socket that only ends the shell attaches as usual, and the session sends exit once it opens.
    func connect(attachment: Int, at size: Terminal.Size, exit: Bool, in session: isolated SessionActor) {
        // A shell with no ID ended with its socket, so ending it needs nothing opened.
        if exit, !hasID {
            session.handle(.exit(attachment: attachment))
            return
        }
        session.socketAttempts += 1
        self.attachment = attachment
        number = session.socketAttempts
        exiting = false
        let next: URLSessionWebSocketTask
        do { next = try makeSocket(size) } catch {
            session.handle(.dropped(attachment: attachment, code: 1006))
            return
        }
        // A replay of a thousand rows of styled history can exceed URLSession's 1 MiB default.
        next.maximumMessageSize = max(next.maximumMessageSize, 64 * 1024 * 1024)
        socket = next
        session.frameTrace?.record("open", attachment: number)
        next.resume()
        session.handle(.opened(attachment: attachment))
    }

    func disconnect(in session: isolated SessionActor) -> Task<Void, Error>? {
        guard let current = socket else { return nil }
        socket = nil
        let number = number
        let cancel = { @Sendable (session: isolated SessionActor) in
            session.frameTrace?.record("cancel", attachment: number, closeCode: current.closeCode.rawValue)
            current.cancel(with: .normalClosure, reason: nil)
        }
        // The exit goes out before the socket closes.
        if exiting { return session.orderWrite(cancel) }
        cancel(session)
        return nil
    }

    func write(_ write: SessionActor.Write, in session: isolated SessionActor) -> Task<Void, Error>? {
        guard let current = socket else { return nil }
        let attachment = attachment, number = number
        let message: URLSessionWebSocketTask.Message, traced: String?
        switch write {
        case .input(let bytes): (message, traced) = (.data(Data(bytes)), "input-write")
        case .reply(let bytes): (message, traced) = (.data(Data(bytes)), nil)
        case .resize(let size):
            (message, traced) = (.string(#"{"type":"resize","cols":\#(size.columns),"rows":\#(size.rows)}"#), "control-write")
        case .exit:
            exiting = true
            (message, traced) = (.string(#"{"type":"exit"}"#), "control-write")
        }
        let isExit = if case .exit = write { true } else { false }
        return session.orderWrite { session in
            // The exit goes out on the socket the session lets go of as it closes.
            guard isExit || session.webSocket?.socket === current else { throw CancellationError() }
            if let traced { session.frameTrace?.record(traced, attachment: number, message: message) }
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
        let attachment = attachment, number = number
        let message: URLSessionWebSocketTask.Message
        do {
            message = try await current.receive()
        } catch {
            session.frameTrace?.record("receive-error", attachment: number, note: String(describing: error),
                                       stale: socket !== current, closeCode: current.closeCode.rawValue)
            guard socket === current else { return }
            socket = nil
            current.cancel(with: .normalClosure, reason: nil)
            await session.respond(to: .dropped(attachment: attachment, code: current.closeCode.rawValue))
            return
        }
        session.frameTrace?.record("observed", attachment: number, message: message, stale: socket !== current)
        guard socket === current else { return }
        let event = self.event(for: message, attachment: attachment, number: number, in: session)
        // The server broke the protocol, so the session stops rather than repeat the error on another socket.
        if await session.respond(to: event) == .idle { throw SessionActor.TransportError.unexpectedMessage }
    }

    private func event(for message: URLSessionWebSocketTask.Message, attachment: Int, number: Int,
                       in session: isolated SessionActor) -> SessionState.Event {
        switch message {
        case .data(let bytes):
            session.binary = bytes
            return .binary(attachment: attachment)
        case .string(let json):
            guard let control = try? JSONDecoder().decode(ServerControl.self, from: Data(json.utf8)) else { break }
            switch control.type {
            case .ready:
                guard let resumed = control.resumed else { break }
                session.frameTrace?.record("ready", attachment: number, message: message)
                return .ready(attachment: attachment, resumed: resumed)
            case .resize:
                guard let columns = control.cols, let rows = control.rows, columns > 0, rows > 0 else { break }
                session.frameTrace?.record("resize", attachment: number, message: message)
                return .answer(attachment: attachment, .init(columns: columns, rows: rows))
            case .exit:
                session.frameTrace?.record("exit", attachment: number, message: message)
                return .exit(attachment: attachment)
            }
        @unknown default: break
        }
        return .malformed(attachment: attachment)
    }

    func hide(in session: isolated SessionActor) {
        session.frameTrace?.record("detach", attachment: number)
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
                  sleepForRetry: sleepForRetry, observer: nil)
        guard let size else { return }
        await handle(.fit(size))
        await show()
    }

    init(observer: TerminalSession.MetadataObserver, sleepForRetry: @escaping @Sendable (Duration) async throws -> Void,
         hasID: Bool = true, makeSocket: @escaping WebSocketTransport.Factory) {
        self.init(transport: WebSocketTransport(hasID: hasID, makeSocket: makeSocket), size: nil, palette: .default,
                  sleepForRetry: sleepForRetry, observer: observer)
    }

    fileprivate var webSocket: WebSocketTransport? { transport as? WebSocketTransport }
}
