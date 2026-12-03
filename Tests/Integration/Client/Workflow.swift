import Foundation
import Thrush
import ThrushFixtures

extension Integration {
    /// Exercise the same socket and parser as the native hosts against an input-gated recorded PTY.
    static func runWorkflow(named name: String, at endpoint: URL) async throws {
        let fixture = try Recording.load(named: name)
        let sessionID = fixture.events.compactMap(\.lifecycle).first?.sessionId ?? "r5-" + name
        var size = Terminal.Size(columns: fixture.columns, rows: fixture.rows)
        var palette = Terminal.Palette.default
        let socket = terminalSocket(at: endpoint, sessionID: sessionID)
        var session = SessionActor(size: size, palette: palette, makeSocket: socket)
        try await expectEqual(session.nextEvent(), .ready(resumed: false), "The first event for \(name)")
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
                    try await expectEqual(session.nextEvent(), .ready(resumed: resumed), "The attachment at \(event.name)")
                }
            }
            if let nextPalette = event.palette {
                palette = nextPalette
                await session.setPalette(palette, cursor: .white)
            }
            if let requested = event.resize {
                size = .init(columns: requested.columns, rows: requested.rows)
                try await session.sendResize(to: size)
                try await expectEqual(session.nextEvent(), .output, "The answer to the resize at \(event.name)")
                try await expectEqual(session.snapshot().size, size, "The grid at the resize answer for \(event.name)")
            }
            if let input = event.semanticInput { try await session.send(input) }
            if !event.bytes.isEmpty {
                try await expectEqual(session.nextEvent(), expectedOutput, "The event for \(event.name)")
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
