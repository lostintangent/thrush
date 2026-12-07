import Foundation
import Thrush

private let sockets = URLSession(configuration: .ephemeral)

/// Opens each attachment's socket the way `TerminalClient(url:id:urlSession:)` does. Pass a separate URLSession
/// to act as a second app.
func terminalSocket(at endpoint: URL, id: String, in urlSession: URLSession = sockets)
    -> @Sendable (Terminal.Size) throws -> URLSessionWebSocketTask {
    { size in
        guard let url = TerminalClient.socketURL(endpoint, id: id, size: size) else { throw URLError(.badURL) }
        return urlSession.webSocketTask(with: url)
    }
}
