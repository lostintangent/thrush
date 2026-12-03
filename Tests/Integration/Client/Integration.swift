import Foundation
import Thrush
import ThrushFixtures

/// A failure that names the file and line that found it.
struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String, fileID: String = #fileID, line: Int = #line) {
        description = "\(fileID):\(line): \(message)"
    }
}

/// Fails unless `actual` equals `expected`, printing both. Bytes, and strings with control
/// characters, read the way the recordings do, such as ESCOA.
func expectEqual<Value: Equatable>(_ actual: Value, _ expected: Value, _ message: @autoclosure () -> String,
                                   fileID: String = #fileID, line: Int = #line) throws {
    guard actual != expected else { return }
    throw Failure("\(message()): expected \(printable(expected)), got \(printable(actual))", fileID: fileID, line: line)
}

private func printable(_ value: Any) -> String {
    let mirror = Mirror(reflecting: value)
    if mirror.displayStyle == .optional { return mirror.children.first.map { printable($0.value) } ?? "nil" }
    return switch value {
    case let bytes as Data: Checkpoint.printable(Array(bytes))
    case let text as String where text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }):
        Checkpoint.printable(Array(text.utf8))
    case let text as String: String(reflecting: text)
    case let items as [Any]: "[" + items.map(printable).joined(separator: ", ") + "]"
    default: String(describing: value)
    }
}

/// Drives the same attachment, input and row access that an app uses.
@main
struct Integration {
    static func main() async throws {
        let arguments = CommandLine.arguments
        if arguments.count == 4, arguments[1] == "--workflow", let endpoint = URL(string: arguments[3]) {
            try await runWorkflow(named: arguments[2], at: endpoint)
            return
        }
        if arguments.count == 3, arguments[1] == "--lifecycle", let endpoint = URL(string: arguments[2]) {
            try await Lifecycle(endpoint: endpoint).run()
            try await Reconnect(endpoint: endpoint).run()
            try await InBandReplay(endpoint: endpoint).run()
            return
        }
        if arguments.count == 6, arguments[1] == "--pty", let endpoint = URL(string: arguments[2]) {
            let directory = URL(filePath: arguments[5], directoryHint: .isDirectory)
            try await runPTY(at: endpoint, token: arguments[3], scenario: arguments[4], directory: directory)
            return
        }
        guard arguments.count == 2, let endpoint = URL(string: arguments[1]) else {
            throw Failure("Usage: ThrushIntegration [--lifecycle | --workflow NAME] SERVER_BASE_URL or ThrushIntegration --pty SERVER_BASE_URL TOKEN SCENARIO DIRECTORY")
        }

        let fixture = try Recording.load(named: "first-bytes")
        let size = Terminal.Size(columns: fixture.columns, rows: fixture.rows)
        // A plus and a space round-trip distinctly through the real server's URLSearchParams.
        let sessionID = "thrush + session"
        let session = SessionActor(size: size, makeSocket: terminalSocket(at: endpoint, sessionID: sessionID))
        try await expectEqual(session.nextEvent(), .ready(resumed: false), "The first event")
        var last: Terminal.Snapshot?
        for event in fixture.events {
            if let input = event.semanticInput {
                try await session.send(input)
                continue
            }
            try await expectEqual(session.nextEvent(), .output, "The event for \(event.name)")
            let snapshot = await session.snapshot()
            try event.verify(snapshot)
            last = snapshot
        }
        let grown = Terminal.Size(columns: size.columns + 1, rows: size.rows + 1)
        try await session.sendResize(to: grown)
        try await expectEqual(session.nextEvent(), .output, "The answer to the last resize")
        try await expectEqual(session.snapshot().size, grown, "The grid after the last resize")
        try await expectEqual(session.nextEvent(), .closed, "The event after the last resize")
        guard let last else { throw Failure("The recording has no output") }
        try await expectEqual(session.text(inRow: last.cursorRow), last.rows[last.cursorRow].text, "The last output at exit")

        // A one-column request needs two columns in the attach URL and every resize.
        let minimum = Terminal.Size(columns: 1, rows: 2)
        let defaults = Terminal.Palette.default
        let light = Terminal.Palette(foreground: defaults.background, background: defaults.foreground, ansi: defaults.ansi)
        let next = SessionActor(size: minimum, palette: light, makeSocket: terminalSocket(at: endpoint, sessionID: sessionID))
        try await expectEqual(next.nextEvent(), .ready(resumed: false), "The two-column grid's first event")
        try await expectEqual(next.snapshot().rows.map(\.text), ["", ""], "The fresh two-column grid")
        try await expectEqual(next.nextEvent(), .output, "The two-column grid's next event")
        try await expectEqual(next.snapshot().rows.map(\.text), ["AB", ""], "The two-column grid after its output")
        let beforeSwitch = await next.snapshot()
        await next.setPalette(defaults, cursor: .white)
        let afterSwitch = await next.snapshot()
        try expectEqual(beforeSwitch.palette, light, "The palette before the switch")
        try expectEqual(afterSwitch.palette, defaults, "The palette after the switch")
        guard afterSwitch.generation != beforeSwitch.generation else { throw Failure("The palette switch kept the screen's generation") }
        try expectEqual(afterSwitch.rows.map(\.generation), beforeSwitch.rows.map(\.generation), "Row generations across the palette switch")
        try expectEqual(afterSwitch.rows.map(\.text), beforeSwitch.rows.map(\.text), "Rows across the palette switch")
        try expectEqual(afterSwitch.cursorColumn, beforeSwitch.cursorColumn, "The cursor across the palette switch")
        try await next.sendResize(to: .init(columns: 5, rows: 3))
        try await next.sendResize(to: minimum)
        try await next.sendResize(to: .init(columns: 2, rows: 2))
        for grid in [Terminal.Size(columns: 5, rows: 3), Terminal.Size(columns: 2, rows: 2)] {
            try await expectEqual(next.nextEvent(), .output, "The answer for \(grid)")
            try await expectEqual(next.snapshot().size, grid, "The grid at its answer")
        }
        try await expectEqual(next.nextEvent(), .output, "The output after the resizes")
        try await expectEqual(next.snapshot().rows.map(\.text), ["XY", "Z"], "The peer and the resized terminal's shared grid")
        try await next.closeShell()
    }
}
