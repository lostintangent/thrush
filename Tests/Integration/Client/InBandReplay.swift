import Foundation
import Synchronization
import Thrush

/// A lagging but connected host gets one new snapshot on its existing socket. Input continues
/// using the visible grid's modes while the peer is holding the serialized binary frame.
struct InBandReplay {
    let endpoint: URL

    func run() async throws {
        let size = Terminal.Size(columns: 16, rows: 3)
        let resized = Terminal.Size(columns: 17, rows: 3)
        let defaults = Terminal.Palette.default
        let palette = Terminal.Palette(foreground: defaults.background, background: defaults.foreground, ansi: defaults.ansi)
        let observed = Mutex<[Data]>([])
        let socket = terminalSocket(at: endpoint, id: "thrush lifecycle")
        let session = await SessionActor(size: size, palette: palette, makeSocket: socket)
        await session.trace(with: AppliedFrames { bytes in observed.withLock { $0.append(bytes) } })
        try await expectEqual(session.nextEvent(), .ready(resumed: false), "The first event")
        try await expectEqual(session.nextEvent(), .output, "The output before in-band replay")
        let old = await session.snapshot()
        try expectEqual(old.history.map(\.text), ["gone"], "History before the stall")
        try expectEqual(old.rows.map(\.text), ["old 1", "old 2", "old 3"], "Rows before the stall")
        try expectEqual(old.modes.applicationCursorKeys, true, "Application cursor keys before the stall")
        try expectEqual(old.modes.bracketedPaste, false, "Bracketed paste before the stall")

        let repair = Task { try await session.nextEvent() }
        defer { repair.cancel() }
        // Wait for the actor to consume the in-band ready. The HTTP barrier below controls when
        // the peer sends the promised replay. No wall-clock delay determines wire order.
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await session.awaitingReplay) {
            guard ContinuousClock.now < deadline else { throw Failure("In-band ready never began receiving the replay") }
            try await Task.sleep(for: .milliseconds(1))
        }
        try await session.sendResize(to: resized)
        try await session.send(.key(.up))
        // The active screen stays as it was until the promised replay arrives.
        let visible = await session.snapshot()
        try await expectEqual(session.status, .connected, "The state awaiting the replay")
        try expectEqual(visible.size, size, "The grid awaiting the replay")
        try expectEqual(visible.palette, palette, "The palette awaiting the replay")
        try expectEqual(visible.generation, old.generation, "The generation awaiting the replay")
        try expectEqual(visible.modes, old.modes, "Modes awaiting the replay")
        try expectEqual([visible.cursorRow, visible.cursorColumn], [old.cursorRow, old.cursorColumn], "The cursor awaiting the replay")
        try expectEqual(visible.history.map(\.text), old.history.map(\.text), "History awaiting the replay")
        try expectEqual(visible.rows.map(\.text), old.rows.map(\.text), "Rows awaiting the replay")

        let (_, response) = try await URLSession.shared.data(from: endpoint.appending(path: "checkpoint/live-replay"))
        try expectEqual((response as? HTTPURLResponse)?.statusCode, 204, "The peer's replay barrier")
        try await expectEqual(repair.value, .replay, "The event for the in-band replay")
        // The replay replaces the old history, the partial OSC, the cursor and the input modes.
        let restored = await session.snapshot()
        try await expectEqual(session.status, .connected, "The state after the replay")
        guard !(await session.awaitingReplay) else { throw Failure("The replay ended incomplete") }
        try expectEqual(restored.palette, palette, "The palette after the replay")
        try expectEqual(restored.size, size, "The grid after the replay")
        try expectEqual(restored.history.map(\.text), ["oldest", "newer"], "History after the replay")
        try expectEqual(restored.rows.map(\.text), ["one", "two", "three"], "Rows after the replay")
        try expectEqual([restored.cursorRow, restored.cursorColumn], [2, 5], "The cursor after the replay")
        try expectEqual(restored.modes.applicationCursorKeys, false, "Application cursor keys after the replay")
        try expectEqual(restored.modes.bracketedPaste, true, "Bracketed paste after the replay")
        // Live output follows the complete repaired screen exactly once.
        try await expectEqual(session.nextEvent(), .output, "The live output after the replay")
        try await expectEqual(session.text(inRow: 2), "three!", "The row live output continues")
        // The resize held through the replay goes out after it, and the terminal takes the grid at the answer.
        try await expectEqual(session.nextEvent(), .output, "The answer to the resize held through the replay")
        try await expectEqual(session.snapshot().size, resized, "The grid at the held resize's answer")
        try await session.send(.key(.up))
        try await session.send(.paste("a\nb"))
        // Final bytes and exit survive the immediately following normal socket close.
        try await expectEqual(session.nextEvent(), .output, "The final output")
        try await expectEqual(session.text(inRow: 2), "bye", "The final row")
        try await expectEqual(session.nextEvent(), .closed, "The event after the final output")
        try await expectEqual(session.status, .closed, "The state after exit")
        guard !(await session.show()), (try? await session.nextEvent()) == nil else {
            throw Failure("A closed session reattached or produced another event")
        }

        let frames = [
            "gone\r\nold 1\r\nold 2\r\nold 3\u{1b}[?1h\u{1b}]0;partial",
            "oldest\r\nnewer\r\none\r\ntwo\r\nthree\u{1b}[?2004h", "!", "\r\nbye",
        ].map { Data($0.utf8) }
        let bytes = frames.reduce(0) { $0 + $1.count }
        try expectEqual(observed.withLock { $0 }, frames, "Applied replay and live frames")
        try await expectEqual(session.receivedBytes, bytes, "Received bytes")

        for invalid in ["in-band fresh ready", "duplicate ready without a replay"] {
            let rejected = await SessionActor(size: size, makeSocket: socket)
            // The attachment stops and keeps its last screen.
            try await expectEqual(rejected.nextEvent(), .ready(resumed: false), "The first event before an \(invalid)")
            try await expectEqual(rejected.nextEvent(), .output, "The output before an \(invalid)")
            guard (try? await rejected.nextEvent()) == nil else { throw Failure("An \(invalid) produced an event") }
            try await expectEqual(rejected.status, .idle, "The state after an \(invalid)")
            guard !(await rejected.awaitingReplay) else { throw Failure("An \(invalid) left the session awaiting a replay") }
            try await expectEqual(rejected.text(inRow: 0), "kept", "The screen after an \(invalid)")
        }
    }
}
