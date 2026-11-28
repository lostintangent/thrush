import Foundation
import Thrush
import ThrushFixtures

extension Integration {
    /// Exercise the same socket and parser as the native hosts against an input-gated recorded PTY.
    static func runWorkflow(named name: String, at endpoint: URL) async throws {
        let fixture = try Recording.load(named: name)
        let clientID = fixture.events.compactMap(\.lifecycle).first?.clientId ?? "r5-" + name
        var size = Terminal.Size(columns: fixture.columns, rows: fixture.rows)
        var palette = Terminal.Palette.default
        let socket = terminalSocket(at: endpoint, clientID: clientID)
        var session = SessionActor(size: size, palette: palette, makeSocket: socket)
        guard try await session.nextEvent() == .ready(resumed: false) else {
            throw Failure("Expected a fresh attachment for \(name)")
        }
        var expectedOutput = SessionActor.Event.output
        var checked = 0, received = 0
        for event in fixture.events {
            if let lifecycle = event.lifecycle {
                switch lifecycle.type {
                case .detach:
                    await session.hide()
                case .ready:
                    session = SessionActor(size: size, palette: palette, makeSocket: socket)
                    let resumed = lifecycle.resumed == true
                    expectedOutput = resumed ? .replay : .output
                    guard try await session.nextEvent() == .ready(resumed: resumed) else {
                        throw Failure("Unexpected attachment at \(event.name)")
                    }
                }
            }
            if let nextPalette = event.palette {
                palette = nextPalette
                await session.setPalette(palette, cursor: .white)
            }
            if let requested = event.resize {
                size = .init(columns: requested.columns, rows: requested.rows)
                try await session.sendResize(to: size)
                guard try await session.nextEvent() == .output, await session.snapshot().size == size else {
                    throw Failure("Expected the answer to the resize at \(event.name)")
                }
            }
            if let input = event.semanticInput { try await session.send(input) }
            if !event.bytes.isEmpty {
                guard try await session.nextEvent() == expectedOutput else {
                    throw Failure("Expected \(expectedOutput) at \(event.name)")
                }
                expectedOutput = .output
                received += event.bytes.count
            }
            if event.checkpoint != nil {
                try event.verify(await session.snapshot())
                checked += 1
            }
        }
        guard expectedOutput == .output else { throw Failure("The recorded workflow ended before its replay") }
        try await session.closeShell()
        print("\(name) passed \(checked) socket checkpoints across \(received) recorded output bytes.")
    }
}
