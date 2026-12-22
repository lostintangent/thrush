import Foundation
import Synchronization
import Testing
@testable import Thrush
import ThrushCore
import ThrushFixtures

/// Each reply and key goes out in a message of its own, in order, and a key is encoded for the modes the program had
/// set by then.
@Test func aSocketCarriesTheFirstBytesExchange() async throws {
    let fixture = try Recording.load(named: "first-bytes")
    let peer = try await ShellTestPeer()
    defer { peer.stop() }
    let client = peer.client(), actor = client.actor
    try await actor.sendResize(to: .init(columns: fixture.columns, rows: fixture.rows))
    try await peer.attach(actor)
    for event in fixture.events {
        if let input = event.semanticInput {
            try await actor.send(input)
        } else {
            try peer.send(event.bytes)
            #expect(try await actor.nextChange() == .output)
            try event.verify(await actor.snapshot())
        }
    }
    let sent = fixture.events.flatMap { [$0.reply, $0.input] }.filter { !$0.isEmpty }
    try await waitFor("The server must hear every reply and key.") { peer.receivedBinary.count == sent.count }
    #expect(peer.receivedBinary == sent.map { String(decoding: $0, as: UTF8.self) })
}

/// A view that hides ends its client's read, and what was typed on the old socket goes nowhere. When it shows again,
/// the screen it had stays until the replay takes its place.
@Test func detachingEndsAReadAndDropsWhatWasTyped() async throws {
    let peer = try await ShellTestPeer()
    defer { peer.stop() }
    let client = peer.client(), actor = client.actor
    try await peer.attach(actor)
    try await peer.send("before", to: actor)
    peer.resumeNextAttachment = true
    func hideAndShow(_ actor: isolated ClientActor) async {
        // Each immediate task enters the actor and stops at its first wait, so both are under way as it detaches.
        let read = Task.immediate { try await actor.nextChange() }
        let typed = Task.immediate { try await actor.send(.text("stale")) }
        actor.detach()
        actor.attach()
        await #expect(throws: (any Error).self) { try await read.value }
        await #expect(throws: CancellationError.self) { try await typed.value }
    }
    await hideAndShow(actor)
    #expect(try await actor.nextChange() == .ready(resumed: true))
    #expect(await actor.text(inRow: 0) == "before")
    try await peer.send("after", to: actor, as: .replay)
    #expect(await actor.text(inRow: 0) == "after")
    try await actor.send(.text("fresh"))
    try await waitFor("The shell must hear what's typed next.") { !peer.receivedBinary.isEmpty }
    #expect(peer.receivedBinary == ["fresh"])
}

/// A client whose shell another took doesn't take it back by itself, whether its view gains focus or shows again. A
/// person takes it back, and what they type meanwhile reaches the shell after its replay.
@Test func aTakenShellWaitsForAPersonToReclaimIt() async throws {
    let peer = try await ShellTestPeer()
    defer { peer.stop() }
    let client = peer.client(), actor = client.actor
    try await peer.attach(actor)
    try await peer.send("before", to: actor)
    peer.displace()
    #expect(try await actor.nextChange() == .displaced)
    await actor.setFocused(true)
    await actor.detach()
    #expect(await !actor.attach())
    await #expect(throws: (any Error).self) { try await actor.send(.focus(true)) }
    #expect(await actor.status == .displaced && peer.opens == 1)

    peer.resumeNextAttachment = true
    try #require(await actor.attach(reclaim: true))
    try await actor.send(.key(.up))
    #expect(try await actor.nextChange() == .ready(resumed: true))
    #expect(await actor.text(inRow: 0) == "before" && peer.receivedBinary.isEmpty)
    try await peer.send("\(esc)[?1h", to: actor, as: .replay)
    try await waitFor("The shell must hear the key.") { !peer.receivedBinary.isEmpty }
    #expect(peer.receivedBinary == ["\(esc)OA"])
}

/// A server that let an idle shell go starts another in its place. The old one's screen moves into history, and what
/// was typed for it never reaches the new one.
@Test func aNewShellKeepsTheOldOnesScreenInHistory() async throws {
    let peer = try await ShellTestPeer()
    defer { peer.stop() }
    let client = peer.client(), actor = client.actor
    try await peer.attach(actor)
    try await peer.send("one\r\ntwo\r\n$", to: actor)
    await actor.detach()
    peer.sendsReady = false
    try #require(await actor.attach())
    try await actor.send(.text("stale"))
    try await waitFor("The socket must open.") { peer.opens == 2 }
    try peer.sendReady()
    #expect(try await actor.nextChange() == .replaced)

    func history() async -> [String] { await actor.snapshot().history.map(\.text) }
    #expect(await history() == ["one", "two", "$"])
    try await actor.send(.key(.up))
    try await waitFor("The new shell must hear the key.") { !peer.receivedBinary.isEmpty }
    #expect(peer.receivedBinary == ["\(esc)[A"])
    // A replay of the new shell leaves the old one's history alone.
    try peer.send(control: #"{"type":"ready","resumed":true}"#)
    try await peer.send("new$ ", to: actor, as: .replay)
    #expect(await history() == ["one", "two", "$"])
    #expect(await actor.text(inRow: 0) == "new$ ")
}

/// A clock without delays. A paused one holds each sleep, whether or not its task is canceled, until the test lets
/// them go, like timer callbacks already on their way.
private actor RetryClock {
    private var paused = false
    private var sleepers: [CheckedContinuation<Void, Never>] = []
    var waiting: Int { sleepers.count }

    func sleep() async {
        if paused { await withCheckedContinuation { sleepers.append($0) } }
    }

    func pause() { paused = true }

    func advance() {
        paused = false
        for sleeper in sleepers { sleeper.resume() }
        sleepers.removeAll()
    }
}

/// Keys typed through an outage reach the shell once each, in order, encoded for the modes its replay restores. One
/// written as the socket failed may have arrived, so it isn't sent again.
@Test func keysTypedThroughAnOutageArriveOnceAfterTheReplay() async throws {
    let peer = try await ShellTestPeer()
    defer { peer.stop() }
    let clock = RetryClock(), attempts = Mutex(0), latest = Mutex<URLSessionWebSocketTask?>(nil)
    let actor = await ClientActor(size: .init(columns: 16, rows: 3), sleep: { _ in await clock.sleep() }) { [socket = peer.socket] size in
        // The server is out of reach for the two attempts that keys make while the client waits.
        if (2...3).contains(attempts.withLock { $0 += 1; return $0 }) { throw URLError(.notConnectedToInternet) }
        let task = socket(size)
        latest.withLock { $0 = task }
        return task
    }
    #expect(try await actor.nextChange() == .ready(resumed: false))
    let writes = Mutex<[String]>([])
    await actor.trace(inputWrites: { bytes in writes.withLock { $0.append(String(decoding: bytes, as: UTF8.self)) } })
    peer.resumeNextAttachment = true

    // The client still believes the socket is open, so the write fails on its way.
    await clock.pause()
    latest.withLock { $0 }?.cancel(with: .goingAway, reason: nil)
    await #expect(throws: (any Error).self) { try await actor.send(.text("uncertain")) }
    #expect(try await actor.nextChange() == .reconnecting)
    try await waitFor("The client must wait to retry.") { await clock.waiting == 1 }
    try await actor.send(.key(.up))
    try await waitFor("The key must try again at once.") { await clock.waiting == 2 }
    try await actor.send(.paste("a\nb"))
    try await waitFor("The paste must try again at once.") { await clock.waiting == 3 }
    await clock.advance()
    var change: ClientActor.Change
    repeat { change = try await actor.nextChange() } while change == .reconnecting
    #expect(change == .ready(resumed: true))
    try await actor.send(.key(.left))
    #expect(writes.withLock { $0 } == ["uncertain"])

    try await peer.send("\(esc)[?1h\(esc)[?2004h", to: actor, as: .replay)
    let typed = ["\(esc)OA", "\(esc)[200~a\rb\(esc)[201~", "\(esc)OD"]
    try await waitFor("The shell must hear every key.") { peer.receivedBinary.count == typed.count }
    #expect(peer.receivedBinary == typed)
    #expect(writes.withLock { $0 } == ["uncertain"] + typed)
}

/// A client that detaches while it waits to retry opens nothing when the wait ends.
@Test func aRetryWaitingAsTheViewHidesOpensNothing() async throws {
    let peer = try await ShellTestPeer()
    defer { peer.stop() }
    let clock = RetryClock()
    let actor = await ClientActor(size: .init(columns: 16, rows: 3), sleep: { _ in await clock.sleep() },
                                  makeSocket: peer.socket)
    #expect(try await actor.nextChange() == .ready(resumed: false))
    await clock.pause()
    peer.drop()
    #expect(try await actor.nextChange() == .reconnecting)
    let read = Task { try await actor.nextChange() }
    try await waitFor("The client must wait to retry.") { await clock.waiting == 1 }
    let attempts = await actor.socketAttempts
    await actor.detach()
    await clock.advance()
    await #expect(throws: (any Error).self) { try await read.value }
    #expect(await actor.status == .idle)
    #expect(await actor.socketAttempts == attempts)
    peer.resumeNextAttachment = true
    try #require(await actor.attach())
    #expect(try await actor.nextChange() == .ready(resumed: true))
}
