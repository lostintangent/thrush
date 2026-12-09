#if os(macOS)
import Darwin
import Foundation
import ThrushCore
import ThrushProtocol
@preconcurrency import Network

private typealias WS = NWProtocolWebSocket
/// The server's key for a shell: the app's ID, or for a socket with no ID, that socket's attachment number.
private enum Key: Hashable { case id(String), socket(Int) }
private typealias State = ServerState<Key>
private struct Control: Decodable { let type: String; let cols, rows: Int? }

/// A shell's PTY, the terminal that keeps its screen for a replay, and the program running in it.
private final class Shell {
    let pty: PseudoTerminal
    var terminal: Terminal
    /// The foreground program last reported to the socket.
    var program: String?
    /// Whether checks of the program run, which they do until a second after the latest output or input.
    var checking = false
    /// When the latest output or input arrived.
    var active = DispatchTime.now()

    init(_ pty: PseudoTerminal, size: Terminal.Size, historyLimit: Int) {
        self.pty = pty
        terminal = Terminal(size: size, historyLimit: historyLimit)
    }
}

/// A client's socket, and how much it has waiting to send.
private final class Connection: @unchecked Sendable {
    let socket: NWConnection
    /// The shell the socket asked for, once its request arrives.
    var key: Key?
    var queuedLiveBytes = 0
    var pendingFrames = 0
    var closing = false
    /// Runs once the socket has sent everything it queued.
    var onDrain: () -> Void = {}

    init(_ socket: NWConnection) { self.socket = socket }

    func send(_ opcode: WS.Opcode, _ data: Data, live: Bool = false, closeCode: WS.CloseCode? = nil) {
        guard !closing || opcode == .close else { return }
        let metadata = WS.Metadata(opcode: opcode)
        if let closeCode { metadata.closeCode = closeCode }
        let context = NWConnection.ContentContext(identifier: "terminal", isFinal: opcode == .close, metadata: [metadata])
        // A replay may be larger than the live budget, so only live output counts toward it.
        let liveBytes = live ? data.count : 0
        queuedLiveBytes += liveBytes
        pendingFrames += 1
        socket.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            queuedLiveBytes -= liveBytes
            pendingFrames -= 1
            if error != nil || opcode == .close { socket.cancel(); return }
            if pendingFrames == 0, !closing { onDrain() }
        })
    }

    func close(_ code: WS.CloseCode, reason: String = "") {
        guard !closing else { return }
        closing = true
        send(.close, Data(reason.utf8), closeCode: code)
    }
}

/// Runs a Mac app's own shells and serves each one over [the terminal protocol](https://github.com/lostintangent/thrush/blob/main/docs/protocol.md)
/// to a `TerminalClient`, so a shell outlives the app's windows and the app itself.
///
/// Each shell is the user's login shell, in their home folder, unless a client names another shell or folder. It
/// starts with what a login gives every app, whoever started the server, and the shell builds the rest. zsh, bash and
/// fish report their working folder to the client before each prompt, and the server reports the program each one runs.
/// The server listens only on 127.0.0.1 and turns away any socket whose URL doesn't carry its secret, so other users and
/// web pages can't reach the shells. A detached shell lives until it ends.
///
/// ```swift
/// TerminalServer.runShellIfLaunched()
/// try TerminalServer(port: 0, secret: secret).run { port in
///     // Tell the app to attach at http://127.0.0.1:port/?secret=…
/// }
/// ```
public final class TerminalServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "thrush.terminal-server")
    private let done = DispatchSemaphore(value: 0)
    private let cleanup = DispatchGroup()
    private let listener: NWListener
    /// The shell a request that names none starts.
    private let shell: String
    /// Whether each shell starts as a login shell, under its name with a leading dash.
    private let login: Bool
    private let directory: URL
    private let environment: [String: String]
    private let historyLimit: Int
    private var failure: NWError?
    private var stopped = false
    /// Decides what happens to every shell and socket, and names each socket by the attachment number it gets here.
    private var state: State
    private var connections: [Int: Connection] = [:]
    private var shells: [Key: Shell] = [:]
    private var attachments = 0
    /// Events waiting for the server, including any its actions raise.
    private var events: [State.Event] = []
    /// The request the server is deciding about.
    private var request: TerminalRequest?
    /// The input the server is deciding about, and the socket it came from.
    private var input = (attachment: 0, bytes: Data())
    /// The output the server is deciding about.
    private var output = Data()
    private var signals: [DispatchSourceSignal] = []

    /// Supervises a shell when the server launched this process to, and otherwise returns.
    ///
    /// The server starts each shell by launching the app's own executable again, which makes the shell's
    /// pseudoterminal its controlling terminal and then starts the shell. Call this first in `main`, before the app
    /// does anything else, so that process becomes the shell's supervisor rather than another copy of the app.
    public static func runShellIfLaunched() {
        let arguments = CommandLine.arguments
        guard arguments.count == 4, arguments[1] == PseudoTerminal.flag else { return }
        exit(PseudoTerminal.supervise(shell: arguments[2], name: arguments[3]))
    }

    /// Creates a server on 127.0.0.1 at `port`, or at a free port the system chooses for 0.
    ///
    /// A client attaches with `secret` as the `secret` item of its URL's query. Make it long and random, such as a
    /// UUID, and give it only to the app's own clients. The server keeps up to `limit` shells, so make that more than
    /// the shells the app keeps open at once. It keeps up to `historyLimit` rows of each shell's history, from 0 to
    /// 10,000, and each client keeps as many.
    public convenience init(port: UInt16, secret: String, limit: Int = 16, historyLimit: Int = 1_000) throws {
        precondition(!secret.isEmpty, "A terminal server needs a secret.")
        let files = FileManager.default
        var shell = getpwuid(getuid()).map { String(cString: $0.pointee.pw_shell) } ?? ""
        if !shell.hasPrefix("/") || !files.isExecutableFile(atPath: shell) { shell = "/bin/zsh" }
        let environment = Self.loginEnvironment(shell: shell)
        let home = environment["HOME"].map { URL(filePath: $0, directoryHint: .isDirectory) }
        try self.init(port: port, secret: secret, limit: limit, historyLimit: historyLimit, shell: shell, login: true,
                      directory: home ?? files.homeDirectoryForCurrentUser, environment: environment)
    }

    /// Creates a server that starts `shell`, or the one a request names, in `directory` with `environment` and what
    /// sets that shell up. A nil `secret` lets any local socket attach.
    package init(port: UInt16, secret: String?, limit: Int, historyLimit: Int = 1_000, shell: String, login: Bool,
                 directory: URL, environment: [String: String]) throws {
        precondition(limit > 0, "A terminal server keeps at least one shell.")
        precondition(Terminal.historyLimits.contains(historyLimit), "History keeps from 0 to 10,000 rows")
        self.historyLimit = historyLimit
        state = State(idleTimeout: nil, limit: limit)
        self.shell = shell
        self.login = login
        self.directory = directory
        self.environment = environment
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        let ws = WS.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 1_048_576
        let upgrade = NWProtocolFramer.Options(definition: Upgrade.definition)
        upgrade[Upgrade.secret] = secret ?? ""
        params.defaultProtocolStack.applicationProtocols = [ws, upgrade]
        listener = try NWListener(using: params)
    }

    /// Serves shells until the process gets SIGINT or SIGTERM, then ends them and returns.
    ///
    /// Once the server listens, it calls `listening` on this thread with its port, so the app can tell its clients
    /// where to attach. Throws when the server can't listen, or what `listening` throws, once the shells have ended.
    public func run(listening: (UInt16) throws -> Void = { _ in }) throws {
        let started = DispatchSemaphore(value: 0)
        queue.sync {
            for number in [SIGINT, SIGTERM] {
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
                source.setEventHandler { [weak self] in self?.stop() }
                signals.append(source)
                source.activate()
            }
            listener.newConnectionHandler = { [weak self] in self?.accept($0) }
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready, .cancelled: started.signal()
                case .failed(let error): self?.failure = error; self?.stop(); started.signal()
                default: break
                }
            }
            listener.start(queue: queue)
        }
        started.wait()
        var failure: (any Error)?
        if let port = queue.sync(execute: { stopped ? nil : listener.port?.rawValue }) {
            do { try listening(port) } catch {
                failure = error
                queue.async { self.stop() }
            }
        }
        done.wait()
        cleanup.wait()
        if let failure = failure ?? queue.sync(execute: { self.failure }) { throw failure }
    }

    private func stop() {
        guard !stopped else { return }
        stopped = true
        listener.cancel()
        signals.forEach { $0.cancel() }
        connections.values.forEach { $0.socket.cancel() }
        shells.values.forEach { $0.pty.stop() }
        done.signal()
    }

    private func accept(_ socket: NWConnection) {
        guard connections.count < 32 else { socket.cancel(); return }
        attachments += 1
        let a = attachments
        let connection = Connection(socket)
        connection.onDrain = { [weak self] in self?.handle(.drained(a)) }
        connections[a] = connection
        socket.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                guard let request = Upgrade.take(socket.endpoint) else { socket.cancel(); return }
                let key = request.id.map(Key.id) ?? .socket(a)
                connection.key = key
                self.request = request
                // A new shell in a full server may end a detached one, so the server learns which still run a program.
                if shells[key] == nil, shells.count >= self.state.limit {
                    for (id, shell) in shells where self.state.attachment(of: id) == nil {
                        handle(.program(id, running: shell.pty.program() != nil))
                    }
                }
                handle(.attach(a, key, request.size, endsWithSocket: request.id == nil))
                read(a, connection)
            case .failed: socket.cancel(); disconnect(a)
            case .cancelled: disconnect(a)
            default: break
            }
        }
        socket.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 10) { [weak connection] in
            if let connection, connection.key == nil, !connection.closing { connection.socket.cancel() }
        }
    }

    private func read(_ a: Int, _ connection: Connection) {
        connection.socket.receiveMessage { [weak self, weak connection] data, context, _, error in
            guard let self, let connection, !connection.closing else { return }
            guard error == nil, let metadata = context?.protocolMetadata(definition: WS.definition) as? WS.Metadata else {
                connection.socket.cancel(); return
            }
            switch metadata.opcode {
            case .binary:
                input = (a, data ?? Data())
                handle(.binary(a))
            case .text:
                let control = data.flatMap { try? JSONDecoder().decode(Control.self, from: $0) }
                if control?.type == "exit" {
                    handle(.exit(a))
                } else if control?.type == "resize", let cols = control?.cols, let rows = control?.rows {
                    handle(.resize(a, .clamped(columns: cols, rows: rows)))
                } else {
                    handle(.malformed(a))
                }
            case .close: close(a, .protocolCode(.normalClosure))
            case .ping, .pong: break
            default: handle(.malformed(a))
            }
            if !connection.closing { read(a, connection) }
        }
    }

    private func disconnect(_ a: Int) {
        if connections.removeValue(forKey: a) != nil { handle(.detach(a)) }
    }

    private func close(_ a: Int, _ code: WS.CloseCode, reason: String = "") {
        guard let connection = connections[a], !connection.closing else { return }
        connection.close(code, reason: reason)
        // A closing socket hears no more output, so the shell's terminal answers in its place.
        handle(.detach(a))
    }

    private func handle(_ event: State.Event) {
        events.append(event)
        // An event an action raises waits for the one that raised it.
        guard events.count == 1 else { return }
        while let event = events.first {
            state.handle(event) { perform($0) }
            events.removeFirst()
        }
    }

    /// Checks the shell's program every tenth of a second until a second after its latest output or input. A program
    /// can start well after the output before it and write nothing, as `sleep` can on a busy Mac.
    private func checkProgram(_ id: Key, _ shell: Shell) {
        shell.active = .now()
        guard !shell.checking else { return }
        shell.checking = true
        checkProgramSoon(id, shell)
    }

    private func checkProgramSoon(_ id: Key, _ shell: Shell) {
        queue.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self, weak shell] in
            guard let self, let shell else { return }
            guard let a = state.attachment(of: id), let connection = connections[a] else {
                shell.checking = false
                return
            }
            let program = shell.pty.program()
            if program != shell.program {
                shell.program = program
                connection.send(.text, Self.control(program: program))
            }
            shell.checking = DispatchTime.now() < shell.active + .seconds(1)
            if shell.checking { checkProgramSoon(id, shell) }
        }
    }

    /// The program control, which names the program or says the shell is back at its prompt.
    private static func control(program: String?) -> Data {
        struct Program: Encodable { var type = "program", name: String? }
        return (try? JSONEncoder().encode(Program(name: program))) ?? Data(#"{"type":"program"}"#.utf8)
    }

    /// The shell a request names, when it's an absolute path to an executable file, or else the server's.
    private func shell(_ path: String?) -> String {
        var isFolder: ObjCBool = false
        guard let path, path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isFolder),
              !isFolder.boolValue, FileManager.default.isExecutableFile(atPath: path) else { return shell }
        return path
    }

    /// The folder a request names, when it's an absolute path to one, or else the server's.
    private func folder(_ path: String?) -> URL {
        var isFolder: ObjCBool = false
        guard let path, path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isFolder),
              isFolder.boolValue else { return directory }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    private func perform(_ action: State.Action) {
        switch action {
        case .spawn(let id, let size):
            do {
                let path = shell(request?.shell)
                let name = login ? "-" + URL(filePath: path).lastPathComponent : path
                let pty = try PseudoTerminal(shell: path, name: name, directory: folder(request?.directory),
                                             environment: Self.settingUp(path, in: environment),
                                             size: size, queue: queue, cleanup: cleanup)
                let shell = Shell(pty, size: size, historyLimit: historyLimit)
                shells[id] = shell
                pty.onOutput = { [weak self, weak shell] bytes in
                    guard let self, let shell, shells[id] === shell else { return }
                    output = bytes
                    let a = state.attachment(of: id)
                    handle(.output(id, queued: a.flatMap { connections[$0]?.queuedLiveBytes } ?? 0))
                    if a != nil { checkProgram(id, shell) }
                }
                pty.onExit = { [weak self, weak shell] in
                    guard let self, let shell, shells[id] === shell else { return }
                    handle(.finished(id))
                    shells.removeValue(forKey: id)
                    shell.pty.stop()
                }
            } catch {
                // A shell that couldn't start ended at once. Its socket closes in place of the ready below.
                events.append(.finished(id))
            }
        case .kill(let id):
            shells.removeValue(forKey: id)?.pty.stop()
        case .forward(let id):
            guard let shell = shells[id] else { return }
            if !shell.pty.write(input.bytes) { close(input.attachment, .protocolCode(.messageTooBig)) }
            checkProgram(id, shell)
        case .resize(let id, let size):
            guard let shell = shells[id] else { return }
            shell.terminal.resize(to: size)
            shell.pty.resize(columns: size.columns, rows: size.rows)
        case .write(let id, let reply):
            guard let shell = shells[id] else { return }
            let answer = shell.terminal.write(Span(viewing: output.bytes))
            if reply, !answer.isEmpty { _ = shell.pty.write(Data(answer)) }
        case .send(let a):
            connections[a]?.send(.binary, output, live: true)
        case .ready(let a, let resumed):
            guard let connection = connections[a] else { return }
            if !resumed, let key = connection.key, shells[key] == nil { return close(a, .protocolCode(.internalServerError)) }
            connection.send(.text, Data(#"{"type":"ready","resumed":\#(resumed),"history":\#(historyLimit)}"#.utf8))
        case .replay(let a, let id):
            guard let connection = connections[a], let shell = shells[id] else { return }
            let replay = Data(shell.terminal.replay())
            guard replay.count <= 64 * 1024 * 1024 else { return close(a, .protocolCode(.messageTooBig)) }
            connection.send(.binary, replay)
            shell.program = shell.pty.program()
            connection.send(.text, Self.control(program: shell.program))
        case .answer(let a, let size):
            connections[a]?.send(.text, Data(#"{"type":"resize","cols":\#(size.columns),"rows":\#(size.rows)}"#.utf8))
        case .sendExit(let a):
            connections[a]?.send(.text, Data(#"{"type":"exit"}"#.utf8))
        case .close(let a, let code):
            switch code {
            case 4000: close(a, .privateCode(4000), reason: "Another client took the shell")
            case 4001: close(a, .privateCode(4001), reason: "The server is full")
            case 1002: close(a, .protocolCode(.protocolError))
            default: close(a, .protocolCode(.normalClosure))
            }
        case .schedule(let id, let timer, let milliseconds):
            queue.asyncAfter(deadline: .now() + .milliseconds(milliseconds)) { [weak self] in
                guard let self else { return }
                handle(.expire(id, timer: timer, willDraw: shells[id]?.terminal.keepsPromptRows ?? false))
            }
        }
    }
}
#endif
