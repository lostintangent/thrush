import Foundation
import ThrushCore

/// Bytes fed to a fresh terminal, with the checkpoints the reference emulator reached on the same bytes.
///
/// `Tests/Fixtures/reference/conformance/harness.mjs` writes these cases from the function corpus,
/// recorded programs and seeded random streams. Thrush never produces its own expectations.
package struct ConformanceCase: Decodable, Sendable {
    enum Step: Sendable {
        case write([UInt8])
        case resize(Terminal.Size)
        /// Gives or takes keyboard focus, as the host would.
        case focus(Bool)
        /// Records a checkpoint. A visible-only checkpoint skips history and the inactive normal screen.
        case checkpoint(String, includesHistory: Bool)
    }

    /// A palette in the reference theme's `#rrggbb` colors.
    struct Colors: Codable, Sendable {
        var foreground: String
        var background: String
        var ansi: [String]

        var thrushPalette: Terminal.Palette {
            func rgb(_ text: String) -> Terminal.RGB {
                let value = UInt32(text.dropFirst(), radix: 16) ?? 0
                return Terminal.RGB(red: UInt8(value >> 16), green: UInt8(truncatingIfNeeded: value >> 8),
                                    blue: UInt8(truncatingIfNeeded: value))
            }
            return Terminal.Palette(foreground: rgb(foreground), background: rgb(background), ansi: ansi.map(rgb))
        }
    }

    /// A readable identity such as `DCH 1 · at the last column`.
    package var name: String
    /// The control function the case exercises, or the program or stream it came from.
    package var subject: String
    package var size: [Int]
    var palette: Colors?
    /// The widths the reference measures the case's text with, or nil for its own.
    var unicode: String?
    var steps: [Step]
    /// The reference's checkpoints, in step order, ending with `end`.
    var expected: [Checkpoint]?

    /// Runs the steps through ThrushCore and records the same checkpoints the reference recorded.
    /// A frame can draw after any step, so each step also draws the screen the way the renderer does.
    package func run() -> [Checkpoint] {
        var terminal = Terminal(size: Terminal.Size(columns: size[0], rows: size[1]), palette: thrushPalette)
        var sent = Checkpoint.Sent()
        var drawing = Drawing()
        var checkpoints: [Checkpoint] = []
        for step in steps {
            if case .checkpoint(let name, let includesHistory) = step {
                var checkpoint = Checkpoint(terminal, name: name, includesHistory: includesHistory, sent: sent)
                checkpoint.misdrawn = drawing.misdrawn
                checkpoints.append(checkpoint)
                drawing.misdrawn = nil
                sent = Checkpoint.Sent()
                continue
            }
            sent += terminal.perform(step)
            drawing.draw(terminal)
        }
        return checkpoints
    }

    /// The renderer draws a row once per generation and reuses that drawing for as long as it draws the terminal,
    /// through resizes and on both screens, so each generation has to name one row's cells.
    private struct Drawing {
        private var rows: [UInt64: [Terminal.Cell]] = [:]
        /// The first cell since the previous checkpoint that shows a drawing of other cells.
        var misdrawn: Checkpoint.Misdrawn?

        mutating func draw(_ terminal: Terminal) {
            for (index, row) in terminal.rows.enumerated() {
                let cells = (0..<terminal.size.columns).map { row[$0] }
                guard let drawn = rows[row.generation] else {
                    rows[row.generation] = cells
                    continue
                }
                guard misdrawn == nil, cells != drawn else { continue }
                // A row drawn at another width differs from the first column only one of them has.
                let column = cells.indices.first { $0 == drawn.count || cells[$0] != drawn[$0] } ?? cells.count
                func cell(_ row: [Terminal.Cell]) -> Checkpoint.Cell {
                    column < row.count ? Checkpoint.Cell(row[column]) : .blank
                }
                misdrawn = Checkpoint.Misdrawn(row: index, column: column, holds: cell(cells), shows: cell(drawn))
            }
        }
    }

    package var input: [UInt8] {
        steps.flatMap { step -> [UInt8] in
            if case .write(let bytes) = step { bytes } else { [] }
        }
    }

    var thrushPalette: Terminal.Palette { palette?.thrushPalette ?? .default }
}

extension Terminal {
    /// Performs a step as the host would and returns what it sent. A checkpoint performs nothing.
    mutating func perform(_ step: ConformanceCase.Step) -> Checkpoint.Sent {
        switch step {
        case .write(let bytes):
            let replies = write(bytes)
            return Checkpoint.Sent(replies: replies, bells: events.bells, notifications: events.notifications)
        case .resize(let size):
            resize(to: size)
        case .focus(let focused) where focused != isFocused:
            isFocused = focused
            return Checkpoint.Sent(replies: encode(.focus(focused)))
        case .focus, .checkpoint:
            break
        }
        return Checkpoint.Sent()
    }
}

extension ConformanceCase.Step: Decodable {
    private enum CodingKeys: String, CodingKey { case write, resize, focus, checkpoint, scope }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let write = try container.decodeIfPresent(String.self, forKey: .write) {
            guard let bytes = Data(base64Encoded: write) else {
                throw DecodingError.dataCorruptedError(forKey: .write, in: container, debugDescription: "Writes are base64")
            }
            self = .write([UInt8](bytes))
        } else if let size = try container.decodeIfPresent([Int].self, forKey: .resize) {
            self = .resize(Terminal.Size(columns: size[0], rows: size[1]))
        } else if let focused = try container.decodeIfPresent(Bool.self, forKey: .focus) {
            self = .focus(focused)
        } else {
            let scope = try container.decodeIfPresent(String.self, forKey: .scope)
            self = .checkpoint(try container.decode(String.self, forKey: .checkpoint), includesHistory: scope != "visible")
        }
    }
}

extension ConformanceCase {
    /// Loads a generated case file, whose checkpoints name lines by index into shared pools.
    package static func load(contentsOf url: URL) throws -> [ConformanceCase] {
        struct File: Decodable { var cases: [ConformanceCase] }
        let data = try Data(contentsOf: url)
        return try LinePool(decoding: data).decoder.decode(File.self, from: data).cases
    }
}

/// A case where the reference itself is wrong, such as a crash or corrupted history.
/// Thrush must differ in exactly the recorded ways, so a change on either side shows up.
package struct ReferenceDefect: Codable {
    /// Why Thrush's result is the right one, written by hand.
    package var reason: String
    package var differences: [Difference]

    package init(reason: String, differences: [Difference]) {
        self.reason = reason
        self.differences = differences
    }
}

/// A function Thrush doesn't match yet, and the cases that show it.
package struct KnownGap: Codable {
    /// Why Thrush differs by choice, written by hand. A gap without one is still to be closed.
    package var reason: String?
    package var cases: [String]

    package init(reason: String?, cases: [String]) {
        self.reason = reason
        self.cases = cases
    }
}

extension ConformanceCase {
    /// The differences from the reference across every checkpoint, or none when Thrush matches.
    package func differences(in actual: [Checkpoint]) -> [Difference] {
        guard let expected else { return [] }
        if actual.count != expected.count {
            return [Difference(checkpoint: "end", path: "checkpoints", reference: "\(expected.count)", thrush: "\(actual.count)")]
        }
        return zip(expected, actual).flatMap { $1.differences(from: $0) }
    }

    /// A readable account of the first checkpoint that differs, with both grids side by side.
    package func report(_ actual: [Checkpoint]) -> String? {
        let differences = differences(in: actual)
        guard let first = differences.first, let expected,
              let reference = expected.first(where: { $0.name == first.checkpoint }),
              let thrush = actual.first(where: { $0.name == first.checkpoint }) else { return nil }
        let input = Checkpoint.printable(self.input)
        var lines = [
            "\(name) differs from the reference at checkpoint \"\(first.checkpoint)\".",
            "Input: \(input.count > 400 ? input.prefix(400) + "…" : input[...])",
            "",
        ]
        lines += differences.filter { $0.checkpoint == first.checkpoint }.prefix(12).map { "  \($0)" }
        // Grid rows are exactly one display column per cell, so the two grids line up.
        let blank = String(repeating: " ", count: reference.size[0])
        let header = "Reference" + String(repeating: " ", count: max(0, reference.size[0] - 9))
        lines += ["", "      \(header)    Thrush"]
        for row in 0..<max(reference.grid.count, thrush.grid.count) {
            let left = reference.grid[safe: row] ?? blank, right = thrush.grid[safe: row] ?? ""
            let marker = reference.active.visible[safe: row] == thrush.active.visible[safe: row] ? " " : "≠"
            lines.append("  \(String(row).leftPadded(to: 2)) │\(left)│ \(marker) │\(right)│")
        }
        lines.append("  cursor: reference row \(reference.cursor.row), column \(reference.cursor.column) · "
                     + "Thrush row \(thrush.cursor.row), column \(thrush.cursor.column)")
        return lines.joined(separator: "\n")
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

private extension String {
    func leftPadded(to width: Int) -> String { String(repeating: " ", count: max(0, width - count)) + self }
}
