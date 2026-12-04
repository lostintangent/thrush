import Darwin
import Foundation
import ThrushCore
import ThrushProtocol
@preconcurrency import Network

private typealias WS = NWProtocolWebSocket
/// The host's key for a shell: the app's ID, or for a socket with no ID, that socket's attachment number.
private enum Key: Hashable { case id(String), socket(Int) }
private typealias Host = HostState<Key>
private struct Control: Decodable { let type: String; let cols, rows: Int? }

/// A shell's PTY, and the terminal that keeps its screen for a replay.
private final class Shell {
    let pty: PseudoTerminal
    var terminal: Terminal

    init(_ pty: PseudoTerminal, size: Terminal.Size) {
        self.pty = pty
        terminal = Terminal(size: size)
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

private final class Server: @unchecked Sendable {
    let queue = DispatchQueue(label: "thrush.pty-server")
    let done = DispatchSemaphore(value: 0)
    let cleanup = DispatchGroup()
    let listener: NWListener
    let shellPath: String
    let directory: URL
    let environment: [String: String]
    var failure: NWError?
    /// Decides what happens to every shell and socket, and names each socket by the attachment number it gets here.
    private var host: Host
    private var connections: [Int: Connection] = [:]
    private var shells: [Key: Shell] = [:]
    private var attachments = 0
    /// Events waiting for the host, including any its actions raise.
    private var events: [Host.Event] = []
    /// The input the host is deciding about, and the socket it came from.
    private var input = (attachment: 0, bytes: Data())
    /// The output the host is deciding about.
    private var output = Data()
    private var signals: [DispatchSourceSignal] = []

    init(port: UInt16, shellPath: String, directory: URL, environment: [String: String], limit: Int) throws {
        host = Host(idleTimeout: 30 * 60_000, limit: limit)
        self.shellPath = shellPath
        self.directory = directory
        self.environment = environment
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        let ws = WS.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 1_048_576
        params.defaultProtocolStack.applicationProtocols = [ws, NWProtocolFramer.Options(definition: Upgrade.definition)]
        listener = try NWListener(using: params)
    }

    func run() {
        for number in [SIGINT, SIGTERM] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { [weak self] in self?.stop() }
            signals.append(source)
            source.activate()
        }
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if let port = listener.port {
                    FileHandle.standardOutput.write(Data("Listening on: http://127.0.0.1:\(port)/\n".utf8))
                }
            case .failed(let error): failure = error; stop()
            default: break
            }
        }
        listener.start(queue: queue)
        done.wait()
        cleanup.wait()
    }

    private func stop() {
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

    private func handle(_ event: Host.Event) {
        events.append(event)
        // An event an action raises waits for the one that raised it.
        guard events.count == 1 else { return }
        while let event = events.first {
            host.handle(event) { perform($0) }
            events.removeFirst()
        }
    }

    private func perform(_ action: Host.Action) {
        switch action {
        case .spawn(let id, let size):
            do {
                let pty = try PseudoTerminal(shell: shellPath, directory: directory, environment: environment, size: size,
                                             queue: queue, cleanup: cleanup)
                let shell = Shell(pty, size: size)
                shells[id] = shell
                pty.onOutput = { [weak self, weak shell] bytes in
                    guard let self, let shell, shells[id] === shell else { return }
                    output = bytes
                    handle(.output(id, queued: host.attachment(of: id).flatMap { connections[$0]?.queuedLiveBytes } ?? 0))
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
            if let shell = shells[id], !shell.pty.write(input.bytes) { close(input.attachment, .protocolCode(.messageTooBig)) }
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
            connection.send(.text, Data(#"{"type":"ready","resumed":\#(resumed)}"#.utf8))
        case .replay(let a, let id):
            guard let connection = connections[a], let shell = shells[id] else { return }
            let replay = Data(shell.terminal.replay())
            guard replay.count <= 64 * 1024 * 1024 else { return close(a, .protocolCode(.messageTooBig)) }
            connection.send(.binary, replay)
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
                self?.handle(.expire(id, timer: timer))
            }
        }
    }
}

func startServer(port: UInt16, shell: String, directory: URL, environment: [String: String], limit: Int) throws {
    let server = try Server(port: port, shellPath: shell, directory: directory, environment: environment, limit: limit)
    server.run()
    if let error = server.failure { throw error }
}
