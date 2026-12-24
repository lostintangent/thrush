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
private final class Shell: @unchecked Sendable {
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

/// What a server hands the build that runs in its place: its port, its file's lock and each shell, with the PTY it reads
/// and the replay that rebuilds its terminal.
private struct Handoff: Codable {
    struct Shell: Codable {
        /// The app's ID, or nil for a shell that ends with its socket, which the next build ends.
        var id: String?
        var columns, rows: Int
        var master: Int32
        var supervisor: pid_t
        var device: dev_t
        var replay: Data
        /// Input the PTY hadn't taken yet.
        var input: Data
    }
    var port: UInt16
    /// The descriptor that holds the lock on the server's file, or nil for a server with no file or one that held no lock.
    var lock: Int32?
    var shells: [Shell]
    /// Names the open file that holds the handoff, in the environment of the build that runs next.
    static let variable = "THRUSH_SERVER_HANDOFF"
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
/// starts with what a login gives every app, whoever started the server, and the variables the app gives it, and the
/// shell builds the rest. zsh, bash and fish report their working folder to the client before each prompt, and the
/// server reports the program each one runs.
/// The server listens only on 127.0.0.1 and turns away any socket whose URL doesn't carry its secret, so other users and
/// web pages can't reach the shells. A detached shell lives until it ends, even through an update, as `run(listening:)`
/// describes. The server keeps its address in a file the app names, where `url(file:)` finds it.
///
/// ```swift
/// TerminalServer.runShellIfLaunched()
/// try TerminalServer(file: file).run()
/// ```
public final class TerminalServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "thrush.terminal-server")
    private let done = DispatchSemaphore(value: 0)
    private let cleanup = DispatchGroup()
    private var listener: NWListener
    /// The shell a request that names none starts.
    private let shell: String
    /// Whether each shell starts as a login shell, under its name with a leading dash.
    private let login: Bool
    private let directory: URL
    private let environment: [String: String]
    /// The variables the app gives each shell by its ID, over `environment`.
    private let variables: @Sendable (String?) -> [String: String]
    private let historyLimit: Int
    private var failure: (any Error)?
    private var stopped = false
    /// Decides what happens to every shell and socket, and names each socket by the attachment number it gets here.
    private var state: State
    private var connections: [Int: Connection] = [:]
    private var shells: [Key: Shell] = [:]
    private var attachments = 0
    /// Events the state has yet to hear, including any its actions raise, each with the request, or the input or output,
    /// it's about, which the actions the state answers with act on.
    private var events: [(event: State.Event, bytes: Data, request: TerminalRequest?)] = []
    private var signals: [DispatchSourceSignal] = []
    /// The file the server serves from, with what it records there.
    private var file: (url: URL, record: Record)?
    /// The descriptor that holds the file's lock while the server runs.
    private var lock: Int32?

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

    /// Creates a server on 127.0.0.1 at the address in `file`, which `url(file:)` picks the first time.
    ///
    /// The server keeps up to `limit` shells, so make that more than the shells the app keeps open at once. It keeps up to
    /// `historyLimit` rows of each shell's history, from 0 to 10,000, and each client keeps as many.
    ///
    /// `environment` gives the variables each new shell starts with, by the ID its client asked for, or nil for a client
    /// with none. They go over what a login gives, and what sets the shell up goes over them. A `PATH` replaces the
    /// login's /usr/bin:/bin:/usr/sbin:/sbin, and the login shell puts the folders /etc/paths names ahead of it, so a
    /// folder the app adds comes after the system's.
    public convenience init(file: URL, limit: Int = 16, historyLimit: Int = 1_000,
                            environment variables: @escaping @Sendable (String?) -> [String: String] = { _ in [:] }) throws {
        let files = FileManager.default
        var shell = getpwuid(getuid()).map { String(cString: $0.pointee.pw_shell) } ?? ""
        if !shell.hasPrefix("/") || !files.isExecutableFile(atPath: shell) { shell = "/bin/zsh" }
        let environment = Self.loginEnvironment(shell: shell)
        let home = environment["HOME"].map { URL(filePath: $0, directoryHint: .isDirectory) }
        try self.init(file: file, limit: limit, historyLimit: historyLimit, shell: shell, login: true,
                      directory: home ?? files.homeDirectoryForCurrentUser, environment: environment, variables: variables)
    }

    /// Creates a server at the address in `file` that starts `shell`, or the one a request names, in `directory` with
    /// the environment `environment(for:shell:)` gives.
    package convenience init(file: URL, limit: Int, historyLimit: Int = 1_000, shell: String, login: Bool,
                             directory: URL, environment: [String: String],
                             variables: @escaping @Sendable (String?) -> [String: String] = { _ in [:] }) throws {
        let record = Self.record(in: file) ?? Self.create(file)
        try self.init(port: record.port, secret: record.secret, limit: limit, historyLimit: historyLimit, shell: shell,
                      login: login, directory: directory, environment: environment, variables: variables)
        self.file = (file, record)
    }

    /// Creates a server that starts `shell`, or the one a request names, in `directory` with the environment
    /// `environment(for:shell:)` gives. A nil `secret` lets any local socket attach.
    package init(port: UInt16, secret: String?, limit: Int, historyLimit: Int = 1_000, shell: String, login: Bool,
                 directory: URL, environment: [String: String],
                 variables: @escaping @Sendable (String?) -> [String: String] = { _ in [:] }) throws {
        precondition(limit > 0, "A terminal server keeps at least one shell.")
        precondition(Terminal.historyLimits.contains(historyLimit), "History keeps from 0 to 10,000 rows")
        self.historyLimit = historyLimit
        state = State(idleTimeout: nil, limit: limit)
        self.shell = shell
        self.login = login
        self.directory = directory
        self.environment = environment
        self.variables = variables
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
    /// A server with a file holds a lock on it while it runs, and returns at once when another server serves from it, so
    /// an app can start one whenever `process(file:)` finds none. When something else took the file's port while no
    /// server ran, it listens at a port the system picks and writes that to the file.
    ///
    /// On SIGHUP, the server runs the app's executable in its own place, as the same process, and hands that build every
    /// shell, its port and its file's lock, so an app that updated serves its shells from its new build. Each client
    /// resumes its shell with the screen it had. `update(file:)` sends SIGHUP once an update replaces the app. A server
    /// built with Thrush 0.14.1 or earlier ends on SIGHUP, as does one that isn't running yet, so signal another server
    /// only when the app knows it hands its shells on. Should the executable not run, the server keeps serving.
    ///
    /// Once the server listens, it calls `listening` on this thread with its port. Throws when the server can't listen,
    /// or what `listening` throws, once the shells have ended.
    public func run(listening: (UInt16) throws -> Void = { _ in }) throws {
        let handoff = Self.takeHandoff()
        if var file {
            // Another server serves from the file.
            guard let lock = try handoff?.lock ?? Self.lock(file.url) else { return }
            self.lock = lock
            file.record.process = getpid()
            try Self.write(file.record, to: lock)
            self.file = file
        }
        defer { lock.map { _ = Darwin.close($0) } }
        let started = DispatchSemaphore(value: 0)
        try queue.sync {
            for number in [SIGINT, SIGTERM, SIGHUP] {
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
                source.setEventHandler { [weak self] in number == SIGHUP ? self?.handOff() : self?.stop() }
                signals.append(source)
                source.activate()
            }
            if let handoff { try adopt(handoff) }
            start(started)
        }
        started.wait()
        var failure: (any Error)?
        if let port = queue.sync(execute: { stopped ? nil : listener.port?.rawValue }) {
            do {
                try record(port)
                try listening(port)
            } catch {
                failure = error
                queue.async { self.stop() }
            }
        }
        done.wait()
        cleanup.wait()
        if let failure = failure ?? queue.sync(execute: { self.failure }) { throw failure }
    }

    /// Starts listening, and signals `started` once the server listens or can't.
    private func start(_ started: DispatchSemaphore, moved: Bool = false) {
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready, .cancelled: started.signal()
            // Only this server serves from its file, so something else took the port while no server listened.
            case .failed(.posix(.EADDRINUSE)) where file != nil && !moved:
                listener.stateUpdateHandler = nil
                listener.cancel()
                do {
                    try listen(at: .any)
                    start(started, moved: true)
                } catch { fail(error) }
            case .failed(let error): fail(error)
            default: break
            }
        }
        listener.start(queue: queue)

        @Sendable func fail(_ error: any Error) {
            failure = error
            stop()
            started.signal()
        }
    }

    /// Listens at `port` once the listener starts.
    private func listen(at port: NWEndpoint.Port) throws {
        let parameters = listener.parameters
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        listener = try NWListener(using: parameters)
    }

    /// Writes where the server listens to its file, with the executable it runs, which `update(file:)` waits for.
    private func record(_ port: UInt16) throws {
        guard var file, let lock else { return }
        file.record.port = port
        file.record.executable = Bundle.main.executablePath
        file.record.inode = file.record.executable.flatMap(Self.inode)
        try Self.write(file.record, to: lock)
        self.file = file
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

    /// Runs the app's executable in this process's place, and hands it every shell through a file it inherits.
    private func handOff() {
        guard !stopped, let executable = Bundle.main.executablePath else { return }
        var handoff = Handoff(port: listener.port?.rawValue ?? 0, lock: lock, shells: [])
        for (key, shell) in shells {
            let id: String? = if case .id(let name) = key { name } else { nil }
            handoff.shells.append(Handoff.Shell(
                id: id, columns: shell.terminal.size.columns, rows: shell.terminal.size.rows, master: shell.pty.fd,
                supervisor: shell.pty.supervisor, device: shell.pty.device,
                replay: id == nil ? Data() : Data(shell.terminal.replay()), input: shell.pty.input))
        }
        // A replay can take megabytes, more than an environment holds, so the build reads them from a file no other
        // process can open.
        guard let file = tmpfile() else { return fail(errno) }
        defer { fclose(file) }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(handoff) else { return fail(EINVAL) }
        guard data.withUnsafeBytes({ fwrite($0.baseAddress, 1, $0.count, file) }) == data.count, fflush(file) == 0
        else { return fail(errno) }
        rewind(file)
        let descriptor = fileno(file)
        var files: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&files)
        defer { posix_spawn_file_actions_destroy(&files) }
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Every other file closes, including this server's sockets, whose clients then resume from the next build. The
        // lock passes on with its descriptor, which can't close on exec, so it's held throughout.
        if let lock { _ = fcntl(lock, F_SETFD, 0) }
        for kept in [0, 1, 2, descriptor] + handoff.shells.map(\.master) + (lock.map { [$0] } ?? []) {
            posix_spawn_file_actions_addinherit_np(&files, kept)
        }
        // SIGHUP stays ignored, so another can't end the next build before it listens for one.
        var defaults = sigset_t(), none = sigset_t()
        sigfillset(&defaults)
        sigdelset(&defaults, SIGHUP)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &none)
        let flags = POSIX_SPAWN_SETEXEC | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attributes, Int16(flags))
        let arguments = CommandLine.arguments.map { strdup($0) } + [nil]
        var environment = ProcessInfo.processInfo.environment
        environment[Handoff.variable] = String(descriptor)
        let entries = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (arguments + entries).forEach { free($0) } }
        fflush(nil)
        var pid: pid_t = 0
        // Only a failure returns.
        fail(posix_spawn(&pid, executable, &files, &attributes, arguments, entries))

        func fail(_ error: Int32) {
            fputs("TerminalServer couldn't run \(executable) in its place: \(String(cString: strerror(error)))\n", stderr)
        }
    }

    /// The handoff a server left this process when it ran this build in its place, read once.
    private static func takeHandoff() -> Handoff? {
        guard let value = getenv(Handoff.variable).map({ String(cString: $0) }) else { return nil }
        unsetenv(Handoff.variable)
        guard let descriptor = Int32(value), descriptor > 2 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard let data = try? file.readToEnd(), let handoff = try? PropertyListDecoder().decode(Handoff.self, from: data)
        else {
            fputs("TerminalServer couldn't read the shells it was handed\n", stderr)
            return nil
        }
        return handoff
    }

    /// Serves the shells a server handed this build, at the port it served them on.
    private func adopt(_ handoff: Handoff) throws {
        if let port = NWEndpoint.Port(rawValue: handoff.port), port != 0 { try listen(at: port) }
        for saved in handoff.shells {
            let size = Terminal.Size(columns: saved.columns, rows: saved.rows)
            let pty = PseudoTerminal(master: saved.master, supervisor: saved.supervisor, device: saved.device,
                                     queue: queue, cleanup: cleanup)
            guard let id = saved.id.map(Key.id) else { pty.stop(); continue }
            let shell = Shell(pty, size: size, historyLimit: historyLimit)
            _ = shell.terminal.write(Span(viewing: saved.replay.bytes))
            keep(shell, as: id)
            handle(.adopt(id, size))
            _ = pty.write(saved.input)
        }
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
                let running = shells.filter { $0.value.pty.program() != nil }.map(\.key)
                handle(.attach(a, key, request.size, endsWithSocket: request.id == nil, running: running), request: request)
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
            case .binary: handle(.binary(a), bytes: data ?? Data())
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

    private func handle(_ event: State.Event, bytes: Data = Data(), request: TerminalRequest? = nil) {
        events.append((event, bytes, request))
        // An event an action raises waits for the one that raised it.
        guard events.count == 1 else { return }
        while let (event, bytes, request) = events.first {
            state.handle(event) { perform($0, bytes: bytes, request: request) }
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

    /// The path a request names, when it's absolute and names a folder or, when `folder` is false, an executable file.
    private static func existing(_ path: String?, folder: Bool) -> String? {
        var isFolder: ObjCBool = false
        guard let path, path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isFolder),
              isFolder.boolValue == folder, folder || FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return path
    }

    /// What `shell` starts with for the ID `id`: the server's environment, the app's variables for the ID over it, and
    /// what sets the shell up over them.
    package func environment(for id: String?, shell: String) -> [String: String] {
        Self.settingUp(shell, in: environment.merging(variables(id)) { $1 })
    }

    /// Keeps `shell` as `id`, and hands the server its output and its end.
    private func keep(_ shell: Shell, as id: Key) {
        shells[id] = shell
        shell.pty.onOutput = { [weak self, weak shell] bytes in
            guard let self, let shell, shells[id] === shell else { return }
            let a = state.attachment(of: id)
            handle(.output(id, queued: a.flatMap { connections[$0]?.queuedLiveBytes } ?? 0), bytes: bytes)
            if a != nil { checkProgram(id, shell) }
        }
        shell.pty.onExit = { [weak self, weak shell] in
            guard let self, let shell, shells[id] === shell else { return }
            handle(.finished(id))
            shells.removeValue(forKey: id)
            shell.pty.stop()
        }
    }

    private func perform(_ action: State.Action, bytes: Data = Data(), request: TerminalRequest? = nil) {
        switch action {
        case .spawn(let id, let size):
            do {
                let path = Self.existing(request?.shell, folder: false) ?? shell
                let name = login ? "-" + URL(filePath: path).lastPathComponent : path
                let folder = Self.existing(request?.directory, folder: true).map { URL(filePath: $0, directoryHint: .isDirectory) }
                let pty = try PseudoTerminal(shell: path, name: name, directory: folder ?? directory,
                                             environment: environment(for: request?.id, shell: path),
                                             size: size, queue: queue, cleanup: cleanup)
                keep(Shell(pty, size: size, historyLimit: historyLimit), as: id)
            } catch {
                // A shell that couldn't start ended at once. Its socket closes in place of the ready below.
                handle(.finished(id))
            }
        case .kill(let id):
            shells.removeValue(forKey: id)?.pty.stop()
        case .forward(let a, let id):
            guard let shell = shells[id] else { return }
            if !shell.pty.write(bytes) { close(a, .protocolCode(.messageTooBig)) }
            checkProgram(id, shell)
        case .resize(let id, let size):
            guard let shell = shells[id] else { return }
            shell.terminal.resize(to: size)
            shell.pty.resize(columns: size.columns, rows: size.rows)
        case .write(let id, let reply):
            guard let shell = shells[id] else { return }
            let answer = shell.terminal.write(Span(viewing: bytes.bytes))
            if reply, !answer.isEmpty { _ = shell.pty.write(Data(answer)) }
        case .send(let a):
            connections[a]?.send(.binary, bytes, live: true)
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
