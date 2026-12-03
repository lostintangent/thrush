import Foundation
import Thrush

private let sockets = URLSession(configuration: .ephemeral)

/// Opens each attachment's socket the way `TerminalSession(server:id:urlSession:)` does. Pass a separate URLSession
/// to act as a second app.
func terminalSocket(at endpoint: URL, id: String, in urlSession: URLSession = sockets)
    -> @Sendable (Terminal.Size) throws -> URLSessionWebSocketTask {
    { size in
        guard let url = TerminalSession.socketURL(server: endpoint, id: id, size: size) else { throw URLError(.badURL) }
        return urlSession.webSocketTask(with: url)
    }
}

/// Hears each binary frame once the session has applied it.
struct AppliedFrames: WebSocketFrameTrace {
    let body: @Sendable (Data) -> Void

    func observe(_ event: String, attachment: Int, message: URLSessionWebSocketTask.Message?,
                 note: String?, stale: Bool?, closeCode: Int?, received: Int?) {
        if event == "applied", case .data(let bytes) = message { body(bytes) }
    }
}
