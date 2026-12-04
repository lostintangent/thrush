import Foundation
import Observation
import ThrushCore
import ThrushProtocol
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A terminal session an app can observe and display in a ``TerminalView``.
///
/// Keep one session per tab or window. A ``TerminalView`` shows it while visible, and the
/// session retains its screen and history while the view is hidden.
@MainActor @Observable public final class TerminalSession {
    /// The last title set by the shell. The initial title is empty.
    public private(set) var title = ""
    /// Whether the session can reach its shell, or has closed. A new session starts disconnected.
    public private(set) var status = Status.disconnected

    /// Whether the session can reach its shell.
    public enum Status: Sendable {
        /// The shell is out of reach for now. The session is connecting or reconnecting, its WebSocket
        /// detached while the view was hidden, or another attachment took the shell.
        case disconnected
        /// The server has every shell it allows open, each with a client. The session keeps trying and connects
        /// once one lets go.
        case full
        /// Input, a resize and ``close()`` reach the shell.
        case connected
        /// The shell exited, ``close()`` finished or an app-supplied transport reached EOF or failed. A closed session
        /// never reconnects, and its final screen stays available. Create a new session to open a shell again.
        /// An expired WebSocket shell is replaced in place instead, so the session stays open.
        case closed
    }

    package let actor: SessionActor

    /// Creates a session on a shell from a server that speaks the
    /// [Thrush terminal protocol](https://github.com/lostintangent/thrush/blob/main/docs/protocol.md).
    ///
    /// Each attachment opens a WebSocket at the server's `socket` path with the shell's ID and the
    /// measured grid. An http or https server is reached over ws or wss, and the server URL's own path
    /// and query stay. Pass the same ID to come back to the same shell, after a relaunch too. Configure
    /// `urlSession` for the server's cookies, headers, proxy and certificate trust.
    ///
    /// The server URL needs a host and an http, https, ws or wss scheme, since no other URL can
    /// connect, and any other URL traps. Check a server URL a person enters before passing it.
    public convenience init(server: URL, id: String, urlSession: URLSession = .shared) {
        precondition(Self.socketURL(server: server, id: id, size: Terminal.Size(columns: 80, rows: 24)) != nil,
                     "A terminal server's URL needs a host and an http, https, ws or wss scheme, not \(server)")
        self.init { observer in
            SessionActor(observer: observer, sleepForRetry: { try await Task.sleep(for: $0) }) { size, exit in
                urlSession.webSocketTask(with: TerminalSession.socketURL(server: server, id: id, size: size, exit: exit)!)
            }
        }
    }

    /// Where a shell's socket opens on a protocol server, or nil when the server's URL can't reach one.
    /// The ID escapes every character but the unreserved ones, so a server reads it intact
    /// whether it decodes a `+` in a query as a plus or as a space. An `exit` socket ends the shell without starting one.
    nonisolated package static func socketURL(server: URL, id: String, size: Terminal.Size, exit: Bool = false) -> URL? {
        let schemes = ["http": "ws", "ws": "ws", "https": "wss", "wss": "wss"]
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard var socket = URLComponents(url: server, resolvingAgainstBaseURL: true), socket.host != nil,
              let scheme = socket.scheme.flatMap({ schemes[$0.lowercased()] }),
              let id = id.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
        socket.scheme = scheme
        socket.fragment = nil
        var path = socket.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        socket.percentEncodedPath = path + "/socket"
        var query = "service=terminal&id=\(id)&cols=\(size.columns)&rows=\(size.rows)"
        if exit { query += "&exit=1" }
        if let server = socket.percentEncodedQuery, !server.isEmpty { query = server + "&" + query }
        socket.percentEncodedQuery = query
        return socket.url
    }

    /// Opens a socket the app's code supplies on each attachment, for tests that script the server.
    convenience init(sleepForRetry: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                     makeSocket: @escaping @Sendable (Terminal.Size) throws -> URLSessionWebSocketTask) {
        self.init { observer in
            SessionActor(observer: observer, sleepForRetry: sleepForRetry) { size, _ in try makeSocket(size) }
        }
    }

    /// Creates a session on a transport supplied by the app.
    ///
    /// The factory opens the program at the view’s first measured grid size. The session
    /// keeps reading while the view is hidden. EOF, a transport failure, or an explicit
    /// close closes the session. Create a new session to open another transport.
    public convenience init(openTransport: @escaping @Sendable (Terminal.Size) async throws -> any TerminalTransport) {
        self.init { observer in SessionActor(observer: observer, openTransport: openTransport) }
    }

    private init(makeActor: (MetadataObserver) -> SessionActor) {
        let observer = MetadataObserver()
        actor = makeActor(observer)
        observer.session = self
    }

    deinit {
        let actor = actor
        Task { await actor.releaseSession() }
    }

    /// Ends the shell from any status, including one another attachment took, and closes the session.
    /// The session never opens another shell.
    ///
    /// For an app-supplied transport, Thrush calls its `close()` method. If the factory is
    /// still opening the transport, Thrush closes it when the factory returns.
    ///
    /// For a WebSocket, Thrush asks the server to end the shell, opening a socket to ask when it has none.
    /// If the server can't be reached, the session closes locally and the server ends the shell once its
    /// orphan window expires.
    ///
    /// Either way, ``status`` is ``Status/closed`` once this returns. It returns once the shell has been told,
    /// or after 3 seconds when the server or transport doesn't answer, and the request keeps trying after that.
    public func close() async { await actor.closeShell() }

    /// A transport read can finish after the app releases the session.
    @MainActor final class MetadataObserver {
        fileprivate weak var session: TerminalSession?
        private var latestRevision: UInt64 = 0

        func apply(title: String, status: Status, copiedText: String?, revision: UInt64) {
            guard let session else { return }
            if let copiedText { Self.copyToPasteboard(copiedText) }
            guard revision > latestRevision else { return }
            latestRevision = revision
            if session.title != title { session.title = title }
            if session.status != status { session.status = status }
        }

        /// A program copies with OSC 52, such as a yank in Neovim or tmux.
        private static func copyToPasteboard(_ text: String) {
            #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            #else
            UIPasteboard.general.string = text
            #endif
        }
    }
}

extension TerminalSession {
    /// An event and the screen from the same turn of the session actor.
    struct Update: Sendable {
        let event: SessionActor.Event
        let screen: Terminal.Snapshot
        /// When the first bytes this update includes arrived, or nil when it includes none, like a resize answer.
        let receivedAt: TimeInterval?
        /// The shell that input typed over this screen belongs to.
        let shellRevision: UInt64
    }

    /// What the session is when a view shows it, from one turn of the session actor.
    struct Showing: Sendable {
        let status: SessionActor.Status
        /// The screen the session kept, nil until a shell has drawn. A closed session always has its final screen.
        let screen: Terminal.Snapshot?
        /// The shell that input typed over this screen belongs to.
        let shellRevision: UInt64
    }
}

extension TerminalSession.Status {
    init(_ status: SessionState.Status, full: Bool) {
        switch status {
        case .connected: self = .connected
        case .closing, .closed: self = .closed
        case .idle, .connecting, .resuming, .waiting, .displaced: self = full ? .full : .disconnected
        }
    }
}

extension SessionActor {
    /// Ordinary output can run ahead of the view. A replay, lifecycle change or DEC synchronized
    /// output must reach the view in order before another socket message is consumed.
    func readUpdates(into output: OutputMailbox, notify: @escaping @MainActor @Sendable () -> Void,
                     deliver: @MainActor @Sendable (TerminalSession.Update) async -> Bool) async throws {
        var synchronized = terminal.modes.synchronizedOutput
        while !Task.isCancelled {
            let update = update(try await nextEvent())
            try Task.checkCancellation()
            let wasSynchronized = synchronized
            synchronized = update.screen.synchronizedOutputID != nil
            if update.event == .output, !wasSynchronized, !synchronized {
                if output.offer(update.screen, receivedAt: update.receivedAt) { Task { @MainActor in notify() } }
                continue
            }
            guard await deliver(update) else { return }
        }
    }

    func show(userInitiated: Bool, palette: Terminal.Palette, cursor: Terminal.RGB) async -> TerminalSession.Showing {
        // An app transport kept its shell while the view was hidden, so that shell hears a new appearance now.
        await setPalette(palette, cursor: cursor)
        show(userInitiated: userInitiated)
        let screen = hasScreen || status == .closing || status == .closed ? snapshot() : nil
        return .init(status: status, screen: screen, shellRevision: shellRevision)
    }

    private func update(_ event: Event) -> TerminalSession.Update {
        defer { pendingReceipt = nil }
        return .init(event: event, screen: snapshot(), receivedAt: pendingReceipt, shellRevision: shellRevision)
    }

    func statusAfterError() -> TerminalSession.Update? {
        switch status {
        case .closed: update(.closed)
        case .displaced: update(.displaced)
        case .connecting, .waiting, .resuming: update(.reconnecting)
        case .idle, .closing, .connected: nil
        }
    }
}
