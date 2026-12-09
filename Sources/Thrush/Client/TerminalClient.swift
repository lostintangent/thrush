import Foundation
import Observation
import ThrushCore
import ThrushProtocol
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A terminal client an app can observe and display in a ``TerminalView``.
///
/// Keep one client per tab or window. A ``TerminalView`` keeps the client attached and its terminal current from
/// its first layout until SwiftUI removes it, hidden or not, and on iPhone while the app is in the foreground. The
/// client keeps its screen and history after that. Release a client the app won't show again, so nothing reads
/// output nobody will see.
@MainActor @Observable public final class TerminalClient {
    /// The last title set by the shell. The initial title is empty.
    public private(set) var title = ""
    /// The directory the shell last reported it's in, a file URL whose host names the shell's computer. It's nil
    /// until the shell reports one, which fish does on its own and other shells do once they're set up to.
    public private(set) var workingDirectory: URL?
    /// How far a program last said a long task has come, such as cargo's build. It's nil without one or once the
    /// terminal resets, and otherwise stays as the program left it, even after the program exits.
    public private(set) var progress: TerminalProgress?
    /// The program running in the shell, such as `vim` or `codex`, or nil while the shell waits at its prompt and once
    /// the client closes. Only `TerminalServer` says, so it stays nil with other servers and an app's own PTY.
    public private(set) var program: String?
    /// The terminal's grid in columns and rows, or nil until the client has a screen. A resize changes it where the
    /// program's answer lands, with the screen that shows it, so it never runs ahead of the text.
    public private(set) var size: Terminal.Size?
    /// The web pages on the shell's computer that its programs printed, such as a dev server's `http://localhost:5173/`,
    /// newest first and each once, up to eight, so an app can offer to open them. Each is an `http` or `https` address
    /// on `localhost`, a name that ends in `.localhost`, a `127` address or `[::1]`, printed as text or as a program's
    /// link, and one that names every address, `0.0.0.0` or `[::]`, reads as `localhost`. An address stays listed after
    /// it leaves the screen, and printing it again brings it to the front. The client reads the screen a moment after
    /// output, so an address that scrolls past sooner isn't listed. Only a local shell's addresses are on this device,
    /// and Thrush doesn't check that anything answers there.
    public private(set) var localAddresses: [URL] = []
    /// Whether the client can reach its shell, or has closed. A new client starts disconnected.
    public private(set) var status = Status.disconnected
    /// Whether the program wrote while the ``TerminalView`` was hidden or its window covered, since the view last
    /// showed, so an app can mark the tab. A replay that restores the screen as a view reattaches doesn't count. An app
    /// clears it when a person no longer needs to hear about that output, as when they mute the tab, and the program's
    /// next write while the view is hidden sets it again.
    public var hasUnseenOutput = false {
        // A hidden view hears no more of the program's writes once it marks one, so clearing the mark lets the next
        // write reach it.
        didSet { if oldValue, !hasUnseenOutput { output?.wakeForNextOutput() } }
    }
    /// Whether the program has turned bracketed paste on, as of the output the app last heard about.
    @ObservationIgnored var bracketsPaste = false
    /// The mailbox of the view that last showed the client, until that view's hide. A view that takes the client from
    /// it, as a tab moved to another window does, draws its newest screen as it shows.
    @ObservationIgnored var output: OutputMailbox?
    /// Called once for each read of output in which the program rang the bell, however many times it rang, so an app
    /// can play a sound, flash or badge the tab. Thrush never sounds or flashes on its own, so an app that leaves this
    /// nil shows nothing. A replay never rings, so a bell rung while no client was attached isn't heard.
    @ObservationIgnored public var onBell: (() -> Void)?
    /// Called for each notification a program posts with OSC 9 or OSC 777, in the order it posts them, such as an
    /// agent saying it's done. A replay never posts one, so a notification posted while no client was attached is
    /// missed.
    @ObservationIgnored public var onNotification: ((TerminalNotification) -> Void)?
    /// Called as the shell starts running a command, such as one a person typed at its prompt. A shell reports its
    /// commands with OSC 133 only when its integration is on, as fish 4's is and zsh's and bash's are under
    /// `TerminalServer`, so without it this is never called.
    @ObservationIgnored public var onCommandStart: (() -> Void)?
    /// Called as the running command ends, with its exit status, or with nil when the shell gave none, such as when its
    /// prompt comes back before the command's end. The client hears only what happens while it's attached, so one that
    /// resumes while a command runs hears it end without hearing it start, and a command that ends while the client is
    /// away isn't heard to end.
    @ObservationIgnored public var onCommandEnd: ((Int32?) -> Void)?

    /// Whether the client can reach its shell.
    public enum Status: Sendable {
        /// The shell is out of reach for now. The client is connecting or reconnecting, its WebSocket
        /// detached while no view held it or the iPhone app was in the background, or another attachment took
        /// the shell.
        case disconnected
        /// The server has every shell it allows open, each with a client or a running program. The client keeps
        /// trying and connects once one lets go.
        case full
        /// Input, a resize and ``close()`` reach the shell.
        case connected
        /// The shell exited, ``close()`` finished or an app's PTY reached EOF or failed. A closed client
        /// never reconnects, and its final screen stays available. Create a new client to open a shell again.
        /// An expired WebSocket shell is replaced in place instead, so the client stays open.
        case closed
    }

    package let actor: ClientActor

    /// Creates a client on a shell from a server that speaks the
    /// [Thrush terminal protocol](https://github.com/lostintangent/thrush/blob/main/docs/protocol.md).
    ///
    /// `url` is where the server takes terminal sockets, and each attachment opens it as given, with the shell's ID
    /// and the measured grid added to its query. An http or https URL is reached over ws or wss, and the URL's own
    /// path and query stay. Pass the same ID to come back to the same shell, after a relaunch too. A client with no
    /// ID gets a shell that ends when its socket closes, as when the view goes or the network drops. Configure
    /// `urlSession` for the server's cookies, headers, proxy and certificate trust.
    ///
    /// A `command` is typed at the first prompt of the shell this client starts, followed by Return, so it's in
    /// the shell's history and the shell stays once the command ends. It's never typed into a shell the client
    /// resumes without having started it, or one that replaces it.
    ///
    /// Pass the `size` the app saved for a shell it restores, the grid its view last had, and the client attaches at
    /// once rather than at its view's first layout, so the view's first frame can draw the shell's screen. The view
    /// resizes the shell once it lays out, if its grid differs. Pass it only for a terminal a person is about to see,
    /// since the client reads its shell's output from then on, as a view that holds it does.
    ///
    /// The URL needs a host and an http, https, ws or wss scheme, since no other URL can connect, and any other URL
    /// traps. Check a URL a person enters before passing it.
    public convenience init(url: URL, id: String? = nil, command: String? = nil, size: Terminal.Size? = nil,
                            urlSession: URLSession = .shared) {
        precondition(Self.socketURL(url, id: id, size: Terminal.Size(columns: 80, rows: 24)) != nil,
                     "A terminal socket's URL needs a host and an http, https, ws or wss scheme, not \(url)")
        self.init { observer in
            let connection = WebSocketConnection(hasID: id != nil) { size in
                urlSession.webSocketTask(with: TerminalClient.socketURL(url, id: id, size: size)!)
            }
            return ClientActor(connection: connection, command: command, observer: observer)
        }
        if let size {
            let mailbox = OutputMailbox()
            output = mailbox
            // Off the main actor, which a launching app holds until its windows show.
            Task.detached { [actor] in await actor.attach(at: size, keepingScreensIn: mailbox) }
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
    convenience init(command: String? = nil,
                     makeSocket: @escaping @Sendable (Terminal.Size) throws -> URLSessionWebSocketTask) {
        self.init { ClientActor(connection: WebSocketConnection(makeSocket: makeSocket), command: command, observer: $0) }
    }

    /// Creates a client on a PTY the app opens, such as a local pseudoterminal or an SSH channel.
    ///
    /// `pty` opens the program at the view’s first measured grid size. The client
    /// keeps reading while the view is hidden. EOF, a PTY failure, or an explicit
    /// close closes the client. Create a new client to open another PTY. During a
    /// drag it resizes the PTY to the first grid at once, then to the newest once the
    /// program has drawn for the last, as a server's shell does.
    ///
    /// The terminal keeps up to `historyLimit` rows of history, from 0 to 10,000, and any other limit traps. A
    /// `command` is typed at the program's first prompt, followed by Return, as a person would type it.
    public convenience init(historyLimit: Int = 1_000, command: String? = nil,
                            pty: @escaping @Sendable (Terminal.Size) async throws -> any PTY) {
        precondition(Terminal.historyLimits.contains(historyLimit),
                     "History keeps from 0 to 10,000 rows, not \(historyLimit)")
        self.init {
            ClientActor(connection: PTYConnection(open: pty), historyLimit: historyLimit, command: command,
                        observer: $0)
        }
    }

    private init(makeActor: (MetadataObserver) -> ClientActor) {
        let observer = MetadataObserver()
        actor = makeActor(observer)
        observer.client = self
    }

    deinit {
        let actor = actor
        Task { await actor.releaseClient() }
    }

    /// Ends the shell from any status, including one another attachment took, and closes the client.
    /// The client never opens another shell.
    ///
    /// For an app's PTY, Thrush calls its `close()` method. If `pty` is
    /// still opening it, Thrush closes it when `pty` returns.
    ///
    /// For a WebSocket, Thrush asks the server to end the shell, opening a socket to ask when it has none.
    /// If the server can't be reached, the client closes locally and the server ends the shell once its
    /// idle timeout passes.
    ///
    /// Either way, ``status`` is ``Status/closed`` once this returns. It returns once the shell has been told,
    /// or after 3 seconds when the server or PTY doesn't answer, and the request keeps trying after that.
    public func close() async { await actor.closeShell() }

    /// Whether pasting `text` would press Return: it holds a line break, and the program hasn't turned bracketed paste
    /// on to hold it, so each line runs as if typed.
    func pastePressesReturn(_ text: String) -> Bool {
        !bracketsPaste && text.utf8.contains { $0 == 0x0a || $0 == 0x0d }
    }

    /// What the program set for the app to show beside the terminal, which program runs and the grid.
    struct Metadata: Equatable, Sendable {
        var title = ""
        /// The URL as the shell sent it, which is empty until it sends one.
        var workingDirectory = ""
        var progress: TerminalProgress?
        var program: String?
        var size: Terminal.Size?
        var localAddresses: [URL] = []
        var bracketsPaste = false
    }

    /// A read can finish after the app releases the client.
    @MainActor final class MetadataObserver {
        fileprivate weak var client: TerminalClient?
        private var latestRevision: UInt64 = 0

        func apply(_ metadata: Metadata, status: Status, copiedText: String?, rang: Bool,
                   notifications: [TerminalNotification], commandEvents: [Terminal.CommandEvent], revision: UInt64) {
            guard let client else { return }
            if let copiedText { Self.copyToPasteboard(copiedText) }
            if revision > latestRevision {
                latestRevision = revision
                if client.title != metadata.title { client.title = metadata.title }
                let workingDirectory = URL(string: metadata.workingDirectory)
                if client.workingDirectory != workingDirectory { client.workingDirectory = workingDirectory }
                if client.progress != metadata.progress { client.progress = metadata.progress }
                if client.program != metadata.program { client.program = metadata.program }
                if client.size != metadata.size { client.size = metadata.size }
                if client.localAddresses != metadata.localAddresses { client.localAddresses = metadata.localAddresses }
                client.bracketsPaste = metadata.bracketsPaste
                if client.status != status { client.status = status }
            }
            // Like a copy, a bell, a notification or a command happened whether or not a later status overtook it.
            if rang { client.onBell?() }
            for notification in notifications { client.onNotification?(notification) }
            for event in commandEvents {
                switch event {
                case .start: client.onCommandStart?()
                case .end(let status): client.onCommandEnd?(status)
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

extension TerminalClient {
    /// An event and the screen from the same turn of the client actor.
    struct Update: Sendable {
        let event: ClientActor.Event
        let screen: Terminal
        /// Whether this update includes bytes from the wire, as a resize answer doesn't.
        let carriesBytes: Bool
        /// The shell that input typed over this screen belongs to.
        let shellRevision: UInt64
    }

    /// What the client is when a view shows it, from one turn of the client actor.
    struct Showing: Sendable {
        let status: ClientActor.Status
        /// The screen the client kept, nil until a shell has drawn. A closed client always has its final screen.
        let screen: Terminal?
        /// The shell that input typed over this screen belongs to.
        let shellRevision: UInt64
    }
}

extension TerminalClient.Status {
    init(_ status: ClientState.Status, full: Bool) {
        switch status {
        case .connected: self = .connected
        case .closing, .closed: self = .closed
        case .idle, .connecting, .resuming, .waiting, .displaced: self = full ? .full : .disconnected
        }
    }
}

extension ClientActor {
    /// Ordinary output can run ahead of the view. A replay, lifecycle change or DEC synchronized
    /// output must reach the view in order before another socket message is consumed.
    func readUpdates(into output: OutputMailbox, notify: @escaping @MainActor @Sendable () -> Void,
                     deliver: @MainActor @Sendable (TerminalClient.Update) async -> Bool) async throws {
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
            output.keep(update.screen)
            guard await deliver(update) else { return }
        }
    }

    /// Shows the client to the view whose `lifetime` this is, or returns nil once another view attached it since.
    func show(lifetime: UInt64, userInitiated: Bool, palette: Terminal.Palette, cursor: Terminal.RGB,
              cellPixels: (width: Int, height: Int)?) async -> TerminalClient.Showing? {
        guard isNewest(lifetime) else { return nil }
        let report = terminal.setPalette(palette, cursor: cursor)
        terminal.cellPixels = cellPixels
        show(userInitiated: userInitiated)
        let screen = hasScreen || status == .closing || status == .closed ? snapshot() : nil
        let showing = TerminalClient.Showing(status: status, screen: screen, shellRevision: shellRevision)
        // An app's PTY kept its shell while the view was hidden, so that shell hears a new appearance now.
        if let report { try? await send(report) }
        return showing
    }

    private func update(_ event: Event) -> TerminalClient.Update {
        defer { pendingBytes = false }
        return .init(event: event, screen: snapshot(), carriesBytes: pendingBytes, shellRevision: shellRevision)
    }

    func statusAfterError() -> TerminalClient.Update? {
        switch status {
        case .closed: update(.closed)
        case .displaced: update(.displaced)
        case .connecting, .waiting, .resuming: update(.reconnecting)
        case .idle, .closing, .connected: nil
        }
    }
}
