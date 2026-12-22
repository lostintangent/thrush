import Foundation
import Synchronization
import Testing
import Thrush
import ThrushFixtures

// A one-use acknowledgement. The deadline only reports a missing callback.
private struct Acknowledgement: Sendable {
    private let signalStream = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))

    func signal() {
        signalStream.continuation.yield(true)
        signalStream.continuation.finish()
    }

    func wait() async throws {
        let timeout = Task {
            try await Task.sleep(for: hang)
            signalStream.continuation.yield(false)
            signalStream.continuation.finish()
        }
        defer { timeout.cancel() }
        var iterator = signalStream.stream.makeAsyncIterator()
        let received = await iterator.next()
        try #require(received == true)
    }
}

enum FailingPTYOperation: CaseIterable, Sendable { case read, write, resize }

actor ControlledPTY: PTY {
    enum Failure: Error { case interrupted }

    private let output = AsyncThrowingStream<Data, any Error>.makeStream()
    private(set) var writes: [Data] = []
    private(set) var closes = 0
    fileprivate nonisolated let closed = Acknowledgement()
    fileprivate nonisolated let reading = Acknowledgement()

    func read() async throws -> Data? {
        reading.signal()
        var iterator = output.stream.makeAsyncIterator()
        return try await iterator.next()
    }

    func emit(_ text: String) { output.continuation.yield(Data(text.utf8)) }
    func interrupt() { output.continuation.finish(throwing: Failure.interrupted) }
    private var failure: FailingPTYOperation?

    func fail(_ operation: FailingPTYOperation) { failure = operation }

    func write(_ bytes: Data) throws {
        // The remote end can receive bytes before the writer learns of a failure.
        writes.append(bytes)
        if failure == .write { throw Failure.interrupted }
    }

    private(set) var resizes: [Terminal.Size] = []

    func resize(to size: Terminal.Size) throws {
        resizes.append(size)
        if failure == .resize { throw Failure.interrupted }
    }
    func close() {
        closes += 1
        output.continuation.finish()
        closed.signal()
    }
}

// A factory that can still deliver its resource after its task is cancelled.
private actor DelayedOpen {
    nonisolated let started = Acknowledgement()
    private var result: CheckedContinuation<ControlledPTY, Never>?

    func open() async -> ControlledPTY {
        await withCheckedContinuation { continuation in
            result = continuation
            started.signal()
        }
    }

    func finish(with pty: ControlledPTY) {
        result?.resume(returning: pty)
        result = nil
    }
}

// Plays a recording at its original chunk boundaries, then reports EOF.
private actor RecordingPTY: PTY {
    private var chunks: [Data]
    private(set) var replies: [Data] = []

    init(_ chunks: [Data]) { self.chunks = chunks.reversed() }

    func read() -> Data? { chunks.popLast() }
    func write(_ bytes: Data) { replies.append(bytes) }
    func resize(to size: Terminal.Size) {}
    func close() {}
}

@MainActor @Test func ptyPlaysTheFirstBytesToExit() async throws {
    let fixture = try Recording.load(named: "first-bytes")
    let chunks = fixture.events.filter { !$0.bytes.isEmpty }.map { Data($0.bytes) }
    let size = Terminal.Size(columns: fixture.columns, rows: fixture.rows)
    let pty = RecordingPTY(chunks)
    let opened = Mutex<[Terminal.Size]>([])
    let client = TerminalClient(pty: { size in
        opened.withLock { $0.append(size) }
        return pty
    })
    try await client.actor.sendResize(to: size)
    #expect(await client.actor.attach())
    #expect(try await client.actor.nextChange() == .ready(resumed: false))
    // Presentation may coalesce output while the client reads from the PTY.
    var change: ClientActor.Change
    repeat { change = try await client.actor.nextChange() } while change == .output

    #expect(change == .closed && client.status == .closed)
    #expect(opened.withLock { $0 } == [size])
    #expect(await client.actor.receivedBytes == chunks.reduce(0) { $0 + $1.count })
    #expect(await pty.replies == fixture.events.filter { !$0.reply.isEmpty }.map { Data($0.reply) })
    try #require(fixture.events.last).verify(await client.actor.snapshot())
}

@MainActor @Test func closingDuringPTYOpenClosesTheLatePTY() async throws {
    let open = DelayedOpen()
    let pty = ControlledPTY()
    let client = TerminalClient(pty: { _ in await open.open() })
    let actor = client.actor
    try await actor.sendResize(to: .init(columns: 20, rows: 4))
    let opening = Task {
        if await actor.attach() { _ = try? await actor.nextChange() }
    }
    try await open.started.wait()

    let closed = Acknowledgement()
    let closing = Task { await client.close(); closed.signal() }
    do {
        try await closed.wait()
    } catch {
        // Release the simulated non-cooperative factory even if close incorrectly waits for it.
        await open.finish(with: pty)
        throw error
    }
    await closing.value
    #expect(client.status == .closed)
    await open.finish(with: pty)
    try await pty.closed.wait()
    await opening.value
    #expect(await pty.closes == 1)
    #expect(await actor.status == .closed)
    #expect(await actor.attach(reclaim: true) == false)
}

@MainActor @Test func releasingClientClosesItsPendingRead() async throws {
    let pty = ControlledPTY()
    var client: TerminalClient? = TerminalClient(pty: { _ in pty })
    weak let observedClient = client
    let actor = try #require(client?.actor)
    try await actor.sendResize(to: .init(columns: 20, rows: 4))
    try #require(await actor.attach())
    try #require(try await actor.nextChange() == .ready(resumed: false))
    try await pty.reading.wait()
    client = nil
    #expect(observedClient == nil)
    try await pty.closed.wait()
    #expect(await pty.closes == 1)
}

@MainActor @Test(arguments: FailingPTYOperation.allCases)
func failedPTYOperationKeepsFinalOutput(_ operation: FailingPTYOperation) async throws {
    let first = ControlledPTY()
    let client = TerminalClient(pty: { _ in first })
    let actor = client.actor
    try await actor.sendResize(to: .init(columns: 20, rows: 4))
    try #require(await actor.attach())
    try #require(try await actor.nextChange() == .ready(resumed: false))
    // Full-screen programs cannot redraw an alternate screen after the PTY fails.
    let finalOutput = "\u{1b}[?1049hlast output"
    await first.emit(finalOutput)
    try #require(try await actor.nextChange() == .output)
    if operation == .read {
        await first.interrupt()
    } else {
        await first.fail(operation)
        await #expect(throws: ControlledPTY.Failure.interrupted) {
            if operation == .write { try await actor.send(.text("uncertain")) }
            else { try await actor.sendResize(to: .init(columns: 6, rows: 4)) }
        }
    }
    try #require(try await actor.nextChange() == .closed)
    #expect(await actor.text(inRow: 0) == "last output")
    #expect(await first.writes == (operation == .write ? [Data("uncertain".utf8)] : []))
    #expect(await first.closes == 1)
    #expect(client.status == .closed)
}
