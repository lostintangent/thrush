import Foundation
import Synchronization
import Thrush

/// Two apps share a shell ID. The peer controls the idle timeout and acknowledges each
/// expected write on the socket that owns the shell.
struct Lifecycle {
    let endpoint: URL
    private let size = Terminal.Size(columns: 16, rows: 3)
    private let palette = Terminal.Palette(
        foreground: Terminal.Palette.default.background, background: Terminal.Palette.default.foreground,
        ansi: Terminal.Palette.default.ansi
    )

    func run() async throws {
        // The tab opens the way a view shows a new session: theme and measured grid first.
        let tab = await TerminalSession(url: endpoint, id: "thrush lifecycle")
        let first = await tab.actor
        await first.setPalette(palette, cursor: .white)
        try await first.sendResize(to: size)
        guard await first.show() else { throw Failure("The new tab did not open its shell") }
        try await expectReady(first, resumed: false)
        try await expectOutput(first, rows: ["old-only", "old", ""])
        try await expectOutput(first, rows: ["old-only", "old", ""])
        let wide = Terminal.Size(columns: 18, rows: 3)
        try await first.sendResize(to: wide)
        try await first.sendResize(to: wide)
        try await expectAnswer(first, to: wide)
        try await expectOutput(first, rows: ["old-only", "old.", ""])

        let beforeHide = await first.snapshot()
        try await resumeWithPendingRead(first)
        try await expectReady(first, resumed: true, retaining: beforeHide)
        try await expectEditorReplay(first, row: "alt")
        try await expectEqual(first.snapshot().size, size, "The grid after replay")
        try await expectOutput(first, rows: ["alt!", "", ""])
        try await first.send(.key(.up))
        try await expectOutput(first, rows: ["alt!A", "", ""])

        let hostSession = URLSession(configuration: .ephemeral)
        defer { hostSession.invalidateAndCancel() }
        let second = await open(in: hostSession)
        try await expectReady(second, resumed: true)
        try await expectEditorReplay(second, row: "alt!A")
        try await expectOutput(second, rows: ["alt!A!", "", ""])
        try await expectDisplacement(first)
        try await second.send(.key(.up))
        try await expectOutput(second, rows: ["alt!A!B", "", ""])
        try await checkpoint("owner-b")

        let beforeReclaim = await first.snapshot()
        guard await first.show(userInitiated: true) else { throw Failure("Could not reclaim the shell") }
        try await first.send(.text("r")) // Delivered only after the same shell replays.
        try await first.sendResize(to: .init(columns: 20, rows: 3))
        try await expectReady(first, resumed: true, retaining: beforeReclaim)
        let editorSize = Terminal.Size(columns: 17, rows: 3)
        try await first.sendResize(to: editorSize)
        try expectRetained(beforeReclaim, in: await first.snapshot())
        try await checkpoint("replay")
        try await expectEditorReplay(first, row: "alt!A!B")
        try await expectAnswer(first, to: editorSize)
        try await expectDisplacement(second)
        try await expectOutput(first, rows: ["alt!A!BR", "", ""])
        try await expectOutput(first, rows: ["one", "two", "shell$"])
        let restored = await first.snapshot()
        try expectEqual(restored.isAlternate, false, "The alternate screen after leaving the editor")
        try expectEqual(restored.history.map(\.text), ["history"], "Shell history after leaving the editor")
        try expectEqual([restored.cursorRow, restored.cursorColumn], [2, 6], "The cursor after leaving the editor")

        await first.hide()
        try await first.sendResize(to: size)
        try await checkpoint("expire")
        guard await first.show() else { throw Failure("Could not attach after the idle timeout") }
        // The peer withholds ready. The old session may hold this input only for its original shell.
        try await first.send(.text("stale"))
        try await checkpoint("ready")
        try await expectEqual(first.nextEvent(), .replaced, "The event after the idle timeout")
        try await expectEqual(first.status, .connected, "The state after replacement")
        guard await tab.status != .closed else { throw Failure("The open tab closed instead of adopting the replacement shell") }
        let previousShell = ["history", "one", "two", "shell$"]
        let fresh = await first.snapshot()
        try expectEqual(fresh.size, size, "The grid after replacement")
        try expectEqual(fresh.palette, palette, "The palette after replacement")
        try expectEqual(fresh.history.map(\.text), previousShell, "History after replacement")
        try expectEqual(fresh.rows.map(\.text), ["", "", ""], "Rows after replacement")
        try expectEqual([fresh.cursorRow, fresh.cursorColumn], [0, 0], "The cursor after replacement")
        try await first.send(.key(.up)) // Immediately accepted on the fresh attachment.
        try await expectOutput(first, rows: ["new$ ", "", ""])
        try await expectOutput(first, rows: ["new$ N", "", ""])
        try await checkpoint("replacement-replay")
        try await expectEqual(first.nextEvent(), .replay, "The new shell's in-band replay")
        let repaired = await first.snapshot()
        try expectEqual(repaired.history.map(\.text), previousShell, "History after the new shell's replay")
        try expectEqual(repaired.rows.map(\.text), ["new$ N", "", ""], "Rows after the new shell's replay")
        try await closeWithPendingRead(first)
        try await checkpoint("closed")
        guard await tab.status == .closed else { throw Failure("Explicit close did not close the tab's session") }
        try await expectClosed(first)

        // The previous socket's displacement must leave the host-owned session usable.
        let observed = Mutex(Data())
        let final = await open(in: hostSession)
        await final.trace(with: AppliedFrames { bytes in observed.withLock { $0.append(bytes) } })
        try await expectReady(final, resumed: false)
        try await expectOutput(final, rows: ["last ", "", ""])
        try await expectOutput(final, rows: ["last bytes", "", ""])
        let expected = Data("last bytes".utf8)
        try await expectEqual(final.nextEvent(), .closed, "The event after the final output")
        try await expectEqual(final.text(inRow: 0), "last bytes", "The final output at exit")
        try expectEqual(observed.withLock { $0 }, expected, "Bytes applied before exit")
        try await expectEqual(final.receivedBytes, expected.count, "Bytes received before exit")
        try await expectClosed(final)
    }

    private func open(in session: URLSession) async -> SessionActor {
        await SessionActor(size: size, palette: palette, makeSocket: terminalSocket(at: endpoint, id: "thrush lifecycle", in: session))
    }

    private func expectReady(_ session: SessionActor, resumed: Bool, retaining previous: Terminal.Snapshot? = nil,
                             fileID: String = #fileID, line: Int = #line) async throws {
        try await expectEqual(session.nextEvent(), .ready(resumed: resumed), "The attachment's first event", fileID: fileID, line: line)
        let grid = await session.snapshot()
        if let previous {
            try expectRetained(previous, in: grid, fileID: fileID, line: line)
        } else {
            try expectEqual(grid.size, size, "A new shell's grid", fileID: fileID, line: line)
            try expectEqual(grid.palette, palette, "A new shell's palette", fileID: fileID, line: line)
            try expectEqual(grid.rows.map(\.text), ["", "", ""], "A new shell's rows", fileID: fileID, line: line)
            try expectEqual(grid.history.map(\.text), [], "A new shell's history", fileID: fileID, line: line)
            try expectEqual(grid.normalHistoryCount, 0, "A new shell's saved history", fileID: fileID, line: line)
            try expectEqual(grid.isAlternate, false, "A new shell's alternate screen", fileID: fileID, line: line)
            try expectEqual([grid.cursorRow, grid.cursorColumn], [0, 0], "A new shell's cursor", fileID: fileID, line: line)
        }
        if resumed {
            try await expectEqual(session.status, .resuming, "A resumed socket's state", fileID: fileID, line: line)
            guard await session.awaitingReplay else { throw Failure("A resumed socket must await its replay", fileID: fileID, line: line) }
        }
    }

    /// The session keeps the screen it had until the replay arrives.
    private func expectRetained(_ previous: Terminal.Snapshot, in current: Terminal.Snapshot,
                                fileID: String = #fileID, line: Int = #line) throws {
        try expectEqual(current.generation, previous.generation, "The retained generation", fileID: fileID, line: line)
        try expectEqual(current.size, previous.size, "The retained grid", fileID: fileID, line: line)
        try expectEqual(current.rows.map(\.text), previous.rows.map(\.text), "The retained rows", fileID: fileID, line: line)
        try expectEqual(current.history.map(\.text), previous.history.map(\.text), "The retained history", fileID: fileID, line: line)
        try expectEqual(current.isAlternate, previous.isAlternate, "The retained alternate screen", fileID: fileID, line: line)
        try expectEqual(current.modes, previous.modes, "The retained modes", fileID: fileID, line: line)
        try expectEqual([current.cursorRow, current.cursorColumn], [previous.cursorRow, previous.cursorColumn],
                        "The retained cursor", fileID: fileID, line: line)
    }

    private func expectOutput(_ session: SessionActor, rows: [String], fileID: String = #fileID, line: Int = #line) async throws {
        try await expectEqual(session.nextEvent(), .output, "The event for \(rows)", fileID: fileID, line: line)
        try await expectEqual(session.snapshot().rows.map(\.text), rows, "Rows after output", fileID: fileID, line: line)
    }

    private func expectAnswer(_ session: SessionActor, to grid: Terminal.Size, fileID: String = #fileID, line: Int = #line) async throws {
        try await expectEqual(session.nextEvent(), .output, "The answer for \(grid)", fileID: fileID, line: line)
        try await expectEqual(session.snapshot().size, grid, "The grid at its answer", fileID: fileID, line: line)
    }

    private func expectEditorReplay(_ session: SessionActor, row: String, fileID: String = #fileID, line: Int = #line) async throws {
        try await expectEqual(session.nextEvent(), .replay, "The editor's replay", fileID: fileID, line: line)
        guard !(await session.awaitingReplay) else { throw Failure("The replay ended incomplete", fileID: fileID, line: line) }
        let grid = await session.snapshot()
        try expectEqual(grid.rows.map(\.text), [row, "", ""], "The replayed editor's rows", fileID: fileID, line: line)
        try expectEqual(grid.isAlternate, true, "The replayed alternate screen", fileID: fileID, line: line)
        try expectEqual(grid.normalHistoryCount, 1, "Saved shell history under the editor", fileID: fileID, line: line)
        try expectEqual([grid.cursorRow, grid.cursorColumn], [0, row.utf8.count], "The replayed cursor", fileID: fileID, line: line)
    }

    private func expectDisplacement(_ session: SessionActor, fileID: String = #fileID, line: Int = #line) async throws {
        try await expectEqual(session.nextEvent(), .displaced, "The old socket's event after close code 4000", fileID: fileID, line: line)
        await session.hide()
        let attempts = await session.socketAttempts
        await session.setFocused(true)
        await session.setFocused(false)
        try await expectEqual(session.status, .displaced, "A displaced session's state", fileID: fileID, line: line)
        guard await !session.show() else {
            throw Failure("Foreground reclaimed a displaced shell without user input", fileID: fileID, line: line)
        }
        try await expectEqual(session.socketAttempts, attempts, "Socket attempts after focus and foreground", fileID: fileID, line: line)
        // A keystroke would reclaim the shell, so a focus report stands in for input the session can't send.
        try await rejectInput(.focus(true), to: session, fileID: fileID, line: line)
    }

    private func expectClosed(_ session: SessionActor, fileID: String = #fileID, line: Int = #line) async throws {
        try await expectEqual(session.status, .closed, "A closed or exited shell's state", fileID: fileID, line: line)
        guard await !session.show() else { throw Failure("Foreground restarted a closed shell", fileID: fileID, line: line) }
        if await session.show(userInitiated: true) {
            throw Failure("Showing a closed session restarted its shell", fileID: fileID, line: line)
        }
        try await rejectInput(.text("stale"), to: session, fileID: fileID, line: line)
    }

    private func rejectInput(_ input: Terminal.Input, to session: SessionActor, fileID: String, line: Int) async throws {
        do { try await session.send(input) }
        catch { return }
        throw Failure("Accepted input outside the active attachment", fileID: fileID, line: line)
    }

    private func resumeWithPendingRead(_ session: isolated SessionActor) async throws {
        // Each immediate task enters the actor and suspends at its first I/O wait. The input is
        // already queued for this socket when we detach, before its writer gets the actor again.
        let pendingRead = Task.immediate { try await session.nextEvent() }
        let pendingInput = Task.immediate { try await session.send(.text("stale")) }
        session.hide()
        try await session.sendResize(to: size)
        guard session.show() else { throw Failure("Could not resume on foreground return") }
        try await checkpoint("detached")
        guard case .failure = await pendingRead.result else { throw Failure("A receive survived detachment") }
        let input = await pendingInput.result
        guard case .failure(let error) = input, error is CancellationError else {
            throw Failure("Detachment must cancel stale input, got \(input)")
        }
        try expectEqual(session.status, .connecting, "The state after foreground return")
    }

    private func closeWithPendingRead(_ session: isolated SessionActor) async throws {
        let pendingRead = Task.immediate { try await session.nextEvent() }
        await session.closeShell()
        let read = await pendingRead.result
        guard case .success(.closed) = read else { throw Failure("A pending receive must hear the close, got \(read)") }
    }

    private func checkpoint(_ name: String) async throws {
        let (_, response) = try await URLSession.shared.data(from: endpoint.appending(path: "checkpoint/\(name)"))
        let status = (response as? HTTPURLResponse)?.statusCode
        guard let status, (200..<300).contains(status) else {
            throw Failure("Peer rejected lifecycle checkpoint \(name) with status \(status.map(String.init) ?? "none")")
        }
    }
}
