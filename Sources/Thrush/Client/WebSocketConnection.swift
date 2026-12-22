import Foundation
import ThrushCore
import ThrushProtocol

/// Connects a client to a protocol server over a WebSocket on its client actor. It opens a socket for each
/// attachment, turns each message into an event and writes the client's input and controls in order.
final class WebSocketConnection: ClientActor.Connection {
    /// Opens a socket at a grid.
    typealias Factory = @Sendable (Terminal.Size) throws -> URLSessionWebSocketTask

    private struct ServerControl: Decodable {
        let type: String
        let resumed: Bool?
        let history: Int?
        let cols: Int?
        let rows: Int?
        let name: String?
    }

    private let makeSocket: Factory
    fileprivate var socket: URLSessionWebSocketTask?
    /// The one read waiting on a socket. A view that shows the client while another view's read still waits shares
    /// it, so each message reaches the client once and the newest view hears it.
    private var pending: (socket: URLSessionWebSocketTask, read: Task<URLSessionWebSocketTask.Message, Error>)?
    private var attachment = 0
    /// Set once the client sends exit, so letting go of the socket waits for that write.
    private var exiting = false

    /// Whether the client names its shell. A shell with no ID ends with its socket, so there's none to come back to.
    let canReattach: Bool

    init(hasID: Bool = true, makeSocket: @escaping Factory) {
        canReattach = hasID
        self.makeSocket = makeSocket
    }

    deinit { socket?.cancel(with: .goingAway, reason: nil) }

    func connect(attachment: Int, at size: Terminal.Size, in client: isolated ClientActor) {
        client.socketAttempts += 1
        self.attachment = attachment
        exiting = false
        let next: URLSessionWebSocketTask
        do { next = try makeSocket(size) } catch {
            client.handle(.dropped(attachment: attachment, code: 1006))
            return
        }
        // A replay of a thousand rows of styled history can exceed URLSession's 1 MiB default.
        next.maximumMessageSize = max(next.maximumMessageSize, 64 * 1024 * 1024)
        socket = next
        next.resume()
        client.handle(.opened(attachment: attachment))
    }

    func disconnect(in client: isolated ClientActor) -> Task<Void, Error>? {
        guard let current = socket else { return nil }
        socket = nil
        guard exiting else {
            current.cancel(with: .normalClosure, reason: nil)
            return nil
        }
        let read = pending.flatMap { $0.socket === current ? $0.read : nil }
        // Once the exit goes out, the socket stays open until the server, having ended the shell, closes it. A server
        // that writes to a socket the client already let go of can fail before it reads the exit, and keep the shell.
        return client.orderWrite { _ in
            let limit = Task {
                try await Task.sleep(for: ClientActor.closeLimit)
                current.cancel(with: .normalClosure, reason: nil)
            }
            _ = await read?.result
            while (try? await current.receive()) != nil {}
            limit.cancel()
            current.cancel(with: .normalClosure, reason: nil)
        }
    }

    func write(_ write: ClientActor.Write, in client: isolated ClientActor) -> Task<Void, Error>? {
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
        return client.orderWrite { client in
            // The exit goes out on the socket the client lets go of as it closes.
            guard isExit || client.webSocket?.socket === current else { throw CancellationError() }
            if case .input(let bytes) = write { client.inputTrace?(bytes) }
            do {
                try await current.send(message)
            } catch {
                if let connection = client.webSocket, connection.socket === current {
                    connection.socket = nil
                    current.cancel(with: .normalClosure, reason: nil)
                    client.handle(.dropped(attachment: attachment, code: current.closeCode.rawValue))
                }
                throw error
            }
        }
    }

    func receive(in client: isolated ClientActor) async throws {
        guard let current = socket else { throw ClientActor.ConnectionError.inactiveConnection }
        let attachment = attachment
        let read: Task<URLSessionWebSocketTask.Message, Error>
        if let pending, pending.socket === current { read = pending.read } else {
            read = Task { try await current.receive() }
            pending = (current, read)
        }
        let result = await read.result
        // Another view's read already handed this message to the client.
        guard pending?.read == read else { return }
        pending = nil
        let message: URLSessionWebSocketTask.Message
        do {
            message = try result.get()
        } catch {
            guard socket === current else { return }
            socket = nil
            current.cancel(with: .normalClosure, reason: nil)
            await client.respond(to: .dropped(attachment: attachment, code: current.closeCode.rawValue))
            return
        }
        guard socket === current else { return }
        let status: ClientActor.Status
        switch message {
        case .data(let bytes): status = await client.respond(to: .binary(attachment: attachment), bytes: bytes)
        case .string(let json):
            guard let event = event(for: json, attachment: attachment, in: client) else {
                return await client.publishMetadata()
            }
            status = await client.respond(to: event)
        @unknown default: status = await client.respond(to: .malformed(attachment: attachment))
        }
        // The server broke the protocol, so the client stops rather than repeat the error on another socket.
        if status == .idle { throw ClientActor.ConnectionError.unexpectedMessage }
    }

    /// The event a control makes, or nil for one that only changes what the app hears, or that this client doesn't
    /// know, which a newer server may send.
    private func event(for json: String, attachment: Int, in client: isolated ClientActor) -> ClientState.Event? {
        guard let control = try? JSONDecoder().decode(ServerControl.self, from: Data(json.utf8)) else {
            return .malformed(attachment: attachment)
        }
        switch control.type {
        case "ready":
            guard let resumed = control.resumed else { return .malformed(attachment: attachment) }
            // A fresh shell runs no program yet, and a resumed one's server says which runs after the replay.
            if !resumed { client.program = nil }
            if let history = control.history {
                client.serverHistoryLimit = min(max(history, Terminal.historyLimits.lowerBound),
                                                 Terminal.historyLimits.upperBound)
            }
            return .ready(attachment: attachment, resumed: resumed)
        case "resize":
            guard let columns = control.cols, let rows = control.rows, columns > 0, rows > 0 else {
                return .malformed(attachment: attachment)
            }
            return .answer(attachment: attachment, .init(columns: columns, rows: rows))
        case "program":
            client.program = control.name
            return nil
        case "exit": return .exit(attachment: attachment)
        default: return nil
        }
    }

    func hide(in client: isolated ClientActor) {
        // The server may have handed the shell to another client without this socket hearing it yet.
        if let current = socket, current.closeCode.rawValue == 4000 {
            socket = nil
            current.cancel(with: .normalClosure, reason: nil)
            client.handle(.dropped(attachment: attachment, code: 4000))
        }
        client.handle(.hide)
    }

    func release(in client: isolated ClientActor) async { hide(in: client) }
}

extension ClientActor {
    /// Opens a WebSocket client for tests and tools that script the server. A sized client shows itself at once.
    nonisolated package init(size: Terminal.Size?, palette: Terminal.Palette = .default, command: String? = nil,
                             sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                             makeSocket: @escaping @Sendable (Terminal.Size) throws -> URLSessionWebSocketTask) async {
        self.init(connection: WebSocketConnection(makeSocket: makeSocket), size: size, palette: palette,
                  command: command, sleep: sleep)
        guard let size else { return }
        await handle(.fit(size))
        await show()
    }

    fileprivate var webSocket: WebSocketConnection? { connection as? WebSocketConnection }
}
