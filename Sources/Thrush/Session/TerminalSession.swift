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
/// Keep one session per tab or window. A ``TerminalView`` keeps the session attached and its terminal current from
/// its first layout until SwiftUI removes it, hidden or not, and on iPhone while the app is in the foreground. The
/// session keeps its screen and history after that. Release a session the app won't show again, so nothing reads
/// output nobody will see.
@MainActor @Observable public final class TerminalSession {
    /// The last title set by the shell. The initial title is empty.
    public private(set) var title = ""
    /// The directory the shell last reported it's in, a file URL whose host names the shell's computer. It's nil
    /// until the shell reports one, which fish does on its own and other shells do once they're set up to.
    public private(set) var workingDirectory: URL?
    /// How far a program last said a long task has come, such as cargo's build. It's nil without one or once the
    /// terminal resets, and otherwise stays as the program left it, even after the program exits.
    public private(set) var progress: TerminalProgress?
    /// The program running in the shell, such as `vim` or `codex`, or nil while the shell waits at its prompt and once
    /// the session closes. Only `TerminalHost` says, so it stays nil with other servers and app-supplied transports.
    public private(set) var program: String?
    /// The terminal's grid in columns and rows, or nil until the session has a screen. A resize changes it where the
    /// program's answer lands, with the screen that shows it, so it never runs ahead of the text.
    public private(set) var size: Terminal.Size?
    /// Whether the session can reach its shell, or has closed. A new session starts disconnected.
    public private(set) var status = Status.disconnected
    /// Whether the program wrote while the ``TerminalView`` was hidden or its window covered, since the view last
    /// showed, so an app can mark the tab. A replay that restores the screen as a view reattaches doesn't count.
    public internal(set) var hasUnseenOutput = false
    /// Called once for each read of output in which the program rang the bell, however many times it rang, so an app
    /// can play a sound, flash or badge the tab. Thrush never sounds or flashes on its own, so an app that leaves this
    /// nil shows nothing. A replay never rings, so a bell rung while no client was attached isn't heard.
    @ObservationIgnored public var onBell: (() -> Void)?
    /// Called for each notification a program posts with OSC 9 or OSC 777, in the order it posts them, such as an
    /// agent saying it's done. A replay never posts one, so a notification posted while no client was attached is
    /// missed.
    @ObservationIgnored public var onNotification: ((TerminalNotification) -> Void)?
    /// Called as the shell starts running a command, such as one a person typed at its prompt. A shell reports its
    /// commands with OSC 133 only when its integration is on, so without it this is never called.
    @ObservationIgnored public var onCommandStart: (() -> Void)?
    /// Called as the running command ends, with its exit status, or with nil when the shell gave none, such as when its
    /// prompt comes back before the command's end. The session hears only what happens while it's attached, so one that
    /// resumes while a command runs hears it end without hearing it start, and a command that ends while the session is
    /// away isn't heard to end.
    @ObservationIgnored public var onCommandEnd: ((Int32?) -> Void)?

    /// Whether the session can reach its shell.
    public enum Status: Sendable {
        /// The shell is out of reach for now. The session is connecting or reconnecting, its WebSocket
        /// detached while no view held it or the iPhone app was in the background, or another attachment took
        /// the shell.
        case disconnected
        /// The server has every shell it allows open, each with a client or a running program. The session keeps
        /// trying and connects once one lets go.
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
    /// `url` is where the server takes terminal sockets, and each attachment opens it as given, with the shell's ID
    /// and the measured grid added to its query. An http or https URL is reached over ws or wss, and the URL's own
    /// path and query stay. Pass the same ID to come back to the same shell, after a relaunch too. A session with no
    /// ID gets a shell that ends when its socket closes, as when the view goes or the network drops. Configure
    /// `urlSession` for the server's cookies, headers, proxy and certificate trust.
    ///
    /// The URL needs a host and an http, https, ws or wss scheme, since no other URL can connect, and any other URL
    /// traps. Check a URL a person enters before passing it.
    public convenience init(url: URL, id: String? = nil, urlSession: URLSession = .shared) {
        precondition(Self.socketURL(url, id: id, size: Terminal.Size(columns: 80, rows: 24)) != nil,
                     "A terminal socket's URL needs a host and an http, https, ws or wss scheme, not \(url)")
        self.init { observer in
            let transport = WebSocketTransport(hasID: id != nil) { size in
                urlSession.webSocketTask(with: TerminalSession.socketURL(url, id: id, size: size)!)
            }
            return SessionActor(transport: transport, observer: observer)
        }
    }

    /// The URL a shell's socket opens, or nil when the app's URL can't reach a socket.
    /// The ID escapes every character but the unreserved ones, so a server reads it intact
    /// whether it decodes a `+` in a query as a plus or as a space.
    nonisolated package static func socketURL(_ url: URL, id: String?, size: Terminal.Size) -> URL? {
        let schemes = ["http": "ws", "ws": "ws", "https": "wss", "wss": "wss"]
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard var socket = URLComponents(url: url, resolvingAgainstBaseURL: true), socket.host != nil,
              let scheme = socket.scheme.flatMap({ schemes[$0.lowercased()] }) else { return nil }
        var query = "cols=\(size.columns)&rows=\(size.rows)"
        if let id {
            guard let id = id.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
            query = "id=\(id)&" + query
        }
        socket.scheme = scheme
        socket.fragment = nil
        if socket.percentEncodedPath.isEmpty { socket.percentEncodedPath = "/" }
        if let own = socket.percentEncodedQuery, !own.isEmpty { query = own + "&" + query }
        socket.percentEncodedQuery = query
        return socket.url
    }

    /// Opens a socket the app's code supplies on each attachment, for tests that script the server.
    convenience init(makeSocket: @escaping @Sendable (Terminal.Size) throws -> URLSessionWebSocketTask) {
        self.init { SessionActor(transport: WebSocketTransport(makeSocket: makeSocket), observer: $0) }
    }

    /// Creates a session on a transport supplied by the app.
    ///
    /// The factory opens the program at the view’s first measured grid size. The session
    /// keeps reading while the view is hidden. EOF, a transport failure, or an explicit
    /// close closes the session. Create a new session to open another transport.
    ///
    /// The terminal keeps up to `historyLimit` rows of history, from 0 to 10,000, and any other limit traps.
    public convenience init(historyLimit: Int = 1_000,
                            openTransport: @escaping @Sendable (Terminal.Size) async throws -> any TerminalTransport) {
        precondition(Terminal.historyLimits.contains(historyLimit),
                     "History keeps from 0 to 10,000 rows, not \(historyLimit)")
        self.init {
            SessionActor(transport: AppTransport(open: openTransport), historyLimit: historyLimit, observer: $0)
        }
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
    /// idle timeout passes.
    ///
    /// Either way, ``status`` is ``Status/closed`` once this returns. It returns once the shell has been told,
    /// or after 3 seconds when the server or transport doesn't answer, and the request keeps trying after that.
    public func close() async { await actor.closeShell() }

    /// What the program set for the app to show beside the terminal, which program runs and the grid.
    struct Metadata: Equatable, Sendable {
        var title = ""
        /// The URL as the shell sent it, which is empty until it sends one.
        var workingDirectory = ""
        var progress: TerminalProgress?
        var program: String?
        var size: Terminal.Size?
    }

    /// A transport read can finish after the app releases the session.
    @MainActor final class MetadataObserver {
        fileprivate weak var session: TerminalSession?
        private var latestRevision: UInt64 = 0

        func apply(_ metadata: Metadata, status: Status, copiedText: String?, rang: Bool,
                   notifications: [TerminalNotification], commandEvents: [Terminal.CommandEvent], revision: UInt64) {
            guard let session else { return }
            if let copiedText { Self.copyToPasteboard(copiedText) }
            if revision > latestRevision {
                latestRevision = revision
                if session.title != metadata.title { session.title = metadata.title }
                let workingDirectory = URL(string: metadata.workingDirectory)
                if session.workingDirectory != workingDirectory { session.workingDirectory = workingDirectory }
                if session.progress != metadata.progress { session.progress = metadata.progress }
                if session.program != metadata.program { session.program = metadata.program }
                if session.size != metadata.size { session.size = metadata.size }
                if session.status != status { session.status = status }
            }
            // Like a copy, a bell, a notification or a command happened whether or not a later status overtook it.
            if rang { session.onBell?() }
            for notification in notifications { session.onNotification?(notification) }
            for event in commandEvents {
                switch event {
                case .start: session.onCommandStart?()
                case .end(let status): session.onCommandEnd?(status)
                }
            }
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
        let screen: Terminal
        /// Whether this update includes bytes from the wire, as a resize answer doesn't.
        let carriesBytes: Bool
        /// The shell that input typed over this screen belongs to.
        let shellRevision: UInt64
    }

    /// What the session is when a view shows it, from one turn of the session actor.
    struct Showing: Sendable {
        let status: SessionActor.Status
        /// The screen the session kept, nil until a shell has drawn. A closed session always has its final screen.
        let screen: Terminal?
        /// The shell that input typed over this screen belongs to.
        let shellRevision: UInt64
        /// The lifetime this show began, which the view's hide names.
        let lifetime: UInt64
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
            synchronized = update.screen.modes.synchronizedOutput
            if update.event == .output, !wasSynchronized, !synchronized {
                if output.offer(update.screen, carriesBytes: update.carriesBytes) { Task { @MainActor in notify() } }
                continue
            }
            guard await deliver(update) else { return }
        }
    }

    func show(userInitiated: Bool, palette: Terminal.Palette, cursor: Terminal.RGB) async -> TerminalSession.Showing {
        let report = terminal.setPalette(palette, cursor: cursor)
        // The lifetime begins before anything suspends, so the hide of a view this one replaces can't land after it.
        show(userInitiated: userInitiated)
        let screen = hasScreen || status == .closing || status == .closed ? snapshot() : nil
        let showing = TerminalSession.Showing(status: status, screen: screen, shellRevision: shellRevision,
                                              lifetime: lifetime)
        // An app transport kept its shell while the view was hidden, so that shell hears a new appearance now.
        if let report { try? await send(report) }
        return showing
    }

    private func update(_ event: Event) -> TerminalSession.Update {
        defer { pendingBytes = false }
        return .init(event: event, screen: snapshot(), carriesBytes: pendingBytes, shellRevision: shellRevision)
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
