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
    /// Whether the shell waits at its prompt, so a command ``send(_:)`` types now runs, and the client hears it start
    /// and end. It's true from the prompt's OSC 133 mark until its command starts, once the shell has shown it marks
    /// its commands, as zsh and bash 4.4 do at their first prompt and fish 4 does once it has run a command. So it's
    /// false while a command runs, in a shell that marks no commands, such as bash 3.2, and while the client isn't
    /// connected, such as before its first view attaches it.
    public private(set) var isAtPrompt = false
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
    /// The mailbox of the view that last attached the client, until it detaches it. A view that takes the client from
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
    /// prompt comes back before the command's end. ``title`` is still the one the command ran under. The client hears
    /// only what happens while it's attached, so one that resumes while a command runs hears it end without hearing it
    /// start, and a command that ends while the client is away isn't heard to end.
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
    /// The URL needs a host and an http, https, ws or wss scheme, since no other URL can connect, and any other URL
    /// traps. Check a URL a person enters before passing it.
    public convenience init(url: URL, id: String? = nil, command: String? = nil, urlSession: URLSession = .shared) {
        precondition(Self.socketURL(url, id: id, size: Terminal.Size(columns: 80, rows: 24)) != nil,
                     "A terminal socket's URL needs a host and an http, https, ws or wss scheme, not \(url)")
        self.init { observer in
            let connection = WebSocketConnection(hasID: id != nil) { size in
                urlSession.webSocketTask(with: TerminalClient.socketURL(url, id: id, size: size)!)
            }
            return ClientActor(connection: connection, command: command, observer: observer)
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

    /// The shell's last `count` commands, oldest first, each with its output and exit status, read from the
    /// terminal's history and screen as the shell marked them with OSC 133, even while a program such as Vim shows its
    /// own screen. A command still running reads its output so far. A shell that marks no commands has none to read,
    /// and neither does a client before its first view attaches it.
    public func commands(last count: Int) async -> [TerminalCommand] { await actor.commands(last: count) }

    /// The screen the program shows, as text: the alternate screen while a program such as Vim shows it, or else the
    /// normal screen's rows, without history or where a person scrolled. Each row is a line, read as a copy reads it
    /// without its trailing spaces, that ends in a line break, and the blank rows after the last text are left out. A
    /// client before its first view attaches it reads a blank screen, "".
    public func screenText() async -> String { await actor.screenText() }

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
    /// Either way, ``status`` is ``Status/closed`` once this returns. It returns once the server has ended the
    /// shell or the PTY has closed, or after 3 seconds when neither answers, and the request keeps trying after that.
    public func close() async { await actor.closeShell() }

    /// Types `text` into the shell as a person would, so `send("make\r")` runs make at a prompt. It's never a
    /// bracketed paste, whatever the program turned on.
    ///
    /// Text waits while the client connects or reconnects, as keys do, and while no view shows a client over a socket,
    /// and goes in order once the shell can take it, after the client's `command`. Like a keystroke, it takes back a
    /// shell another client took. A closed client drops it, as does one already holding 64 KB of input.
    public func send(_ text: String) async { try? await actor.send(.text(text)) }

    /// Whether pasting `text` would press Return: it holds a line break, and the program hasn't turned bracketed paste
    /// on to hold it, so each line runs as if typed.
    func pastePressesReturn(_ text: String) -> Bool {
        !bracketsPaste && text.utf8.contains { $0 == 0x0a || $0 == 0x0d }
    }

    /// The client's status, what the program set for the app to show beside the terminal, which program runs, whether
    /// the shell waits at its prompt and the grid.
    struct Metadata: Equatable, Sendable {
        var status = Status.disconnected
        var title = ""
        /// The URL as the shell sent it, which is empty until it sends one.
        var workingDirectory = ""
        var progress: TerminalProgress?
        var program: String?
        var isAtPrompt = false
        var size: Terminal.Size?
        var localAddresses: [String] = []
        var bracketsPaste = false
    }

    /// A read can finish after the app releases the client.
    @MainActor final class MetadataObserver {
        fileprivate weak var client: TerminalClient?

        func apply(_ metadata: Metadata, events: Terminal.Events) {
            guard let client else { return }
            // An app hears a command end while the title is the one it ran under, not the one the shell sets next.
            for event in events.commands {
                switch event {
                case .start: client.onCommandStart?()
                case .end(let status): client.onCommandEnd?(status)
                }
            }
            if client.title != metadata.title { client.title = metadata.title }
            let workingDirectory = URL(string: metadata.workingDirectory)
            if client.workingDirectory != workingDirectory { client.workingDirectory = workingDirectory }
            if client.progress != metadata.progress { client.progress = metadata.progress }
            if client.program != metadata.program { client.program = metadata.program }
            let isAtPrompt = metadata.isAtPrompt && metadata.status == .connected
            if client.isAtPrompt != isAtPrompt { client.isAtPrompt = isAtPrompt }
            if client.size != metadata.size { client.size = metadata.size }
            let localAddresses = metadata.localAddresses.compactMap { URL(string: $0) }
            if client.localAddresses != localAddresses { client.localAddresses = localAddresses }
            client.bracketsPaste = metadata.bracketsPaste
            if client.status != metadata.status { client.status = metadata.status }
            if let text = events.copiedText { Self.copyToPasteboard(text) }
            if events.bells > 0 { client.onBell?() }
            for notification in events.notifications { client.onNotification?(notification) }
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
    /// A change and the terminal from the same turn of the client actor.
    struct Update: Sendable {
        let change: ClientActor.Change
        /// The terminal, blank until a shell has drawn in it.
        let terminal: Terminal
        /// Whether there's a screen to show. A closed client always has its final one.
        let hasScreen: Bool
        /// Whether this update includes bytes from the wire, as a resize answer doesn't.
        let carriesBytes: Bool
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
            let update = update(try await nextChange())
            try Task.checkCancellation()
            let wasSynchronized = synchronized
            synchronized = update.terminal.modes.synchronizedOutput
            if update.change == .output, !wasSynchronized, !synchronized {
                if output.offer(update.terminal, carriesBytes: update.carriesBytes) { Task { @MainActor in notify() } }
                continue
            }
            output.keep(update.terminal)
            guard await deliver(update) else { return }
        }
    }

    /// Attaches the client to the view whose `lifetime` this is, and returns the update that brings the view to where
    /// the client is, or nil once another view attached it since.
    func attach(lifetime: UInt64, reclaim: Bool, palette: Terminal.Palette, cursor: Terminal.RGB,
                cellPixels: (width: Int, height: Int)?) async -> TerminalClient.Update? {
        guard isNewest(lifetime) else { return nil }
        let report = terminal.setPalette(palette, cursor: cursor)
        terminal.cellPixels = cellPixels
        attach(reclaim: reclaim)
        let change: Change = switch status {
        // The shell stayed connected while no view read it, as an app's PTY does, so the view takes its screen whole.
        case .connected: .replay
        case .displaced: .displaced
        case .closed: .closed
        case .idle, .connecting, .resuming, .waiting, .closing: .reconnecting
        }
        let first = update(change)
        // An app's PTY kept its shell while the view was hidden, so that shell hears a new appearance now.
        if let report { try? await send(report) }
        return first
    }

    private func update(_ change: Change) -> TerminalClient.Update {
        defer { pendingBytes = false }
        return .init(change: change, terminal: snapshot(), hasScreen: hasScreen || status == .closed,
                     carriesBytes: pendingBytes, shellRevision: shellRevision)
    }
}
