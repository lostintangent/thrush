import Foundation
import Network
import Testing

/// A loopback WebSocket peer for testing shell metadata and native attachment lifetimes.
@MainActor final class ShellTestPeer {
    private let listener: NWListener
    private var sockets: [NWConnection] = []
    var automaticallySendsReady = true
    var resumeNextAttachment = false
    /// The history limit each ready names, or nil for a ready that names none.
    var history: Int?
    private(set) var port: UInt16?
    private(set) var opens = 0
    private(set) var closes = 0
    private(set) var receivedText: [String] = []
    private(set) var receivedBinary: [String] = []
    /// How long the peer takes to end a shell whose client sent exit, before it closes the socket as a server does.
    var exitDelay = Duration.zero
    private(set) var endedShells = 0
    private let answers: Bool

    /// A peer that doesn't answer takes each connection and never replies to its WebSocket handshake.
    init(answers: Bool = true) throws {
        self.answers = answers
        let options = NWParameters.tcp
        options.requiredInterfaceType = .loopback
        if answers { options.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0) }
        listener = try NWListener(using: options, on: .any)
        listener.stateUpdateHandler = { [weak self] state in
            guard case .ready = state else { return }
            MainActor.assumeIsolated { self?.port = self?.listener.port?.rawValue }
        }
        listener.newConnectionHandler = { [weak self] socket in
            MainActor.assumeIsolated { self?.accept(socket) }
        }
        listener.start(queue: .main)
    }

    private func accept(_ socket: NWConnection) {
        sockets.append(socket)
        socket.stateUpdateHandler = { [weak self, weak socket] state in
            guard case .ready = state, let socket else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                self.opens += 1
                guard self.answers else { return self.awaitHangUp(socket) }
                if self.automaticallySendsReady {
                    let history = self.history.map { #","history":\#($0)"# } ?? ""
                    let ready = #"{"type":"ready","resumed":\#(self.resumeNextAttachment)\#(history)}"#
                    self.send(ready, opcode: .text, to: socket)
                }
                self.receive(socket)
            }
        }
        socket.start(queue: .main)
    }

    private func awaitHangUp(_ socket: NWConnection) {
        socket.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] _, _, isComplete, error in
            MainActor.assumeIsolated {
                if isComplete || error != nil { self?.closes += 1 } else { self?.awaitHangUp(socket) }
            }
        }
    }

    private func receive(_ socket: NWConnection) {
        socket.receiveMessage { [weak self] data, context, _, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                let ws = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                if ws?.opcode == .text, let data { self.receivedText.append(String(decoding: data, as: UTF8.self)) }
                if ws?.opcode == .text, self.receivedText.last == #"{"type":"exit"}"# {
                    Task {
                        try? await Task.sleep(for: self.exitDelay)
                        self.endedShells += 1
                        self.close(socket, code: .protocolCode(.normalClosure))
                    }
                }
                if ws?.opcode == .binary, let data { self.receivedBinary.append(String(decoding: data, as: UTF8.self)) }
                if ws?.opcode == .close || error != nil {
                    self.closes += 1
                    socket.cancel()
                } else {
                    self.receive(socket)
                }
            }
        }
    }

    func send(_ payload: String, opcode: NWProtocolWebSocket.Opcode) throws {
        let socket = try #require(sockets.last)
        send(payload, opcode: opcode, to: socket)
    }

    private func send(_ payload: String, opcode: NWProtocolWebSocket.Opcode, to socket: NWConnection) {
        let context = NWConnection.ContentContext(identifier: "shell", metadata: [NWProtocolWebSocket.Metadata(opcode: opcode)])
        socket.send(content: Data(payload.utf8), contentContext: context, isComplete: true, completion: .idempotent)
    }

    /// Ends the latest attachment without a close code, as a lost network does.
    func drop() { sockets.last?.cancel() }

    /// Closes the latest attachment with `code`, as a server does when another attachment takes the shell.
    func close(code: NWProtocolWebSocket.CloseCode) throws {
        close(try #require(sockets.last), code: code)
    }

    private func close(_ socket: NWConnection, code: NWProtocolWebSocket.CloseCode) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
        metadata.closeCode = code
        let context = NWConnection.ContentContext(identifier: "shell", isFinal: true, metadata: [metadata])
        socket.send(content: Data(), contentContext: context, isComplete: true, completion: .contentProcessed { _ in socket.cancel() })
    }

    func stop() {
        listener.cancel()
        sockets.forEach { $0.cancel() }
    }
}
