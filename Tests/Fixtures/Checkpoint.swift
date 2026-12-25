import Foundation
import ThrushCore

/// Everything a program can observe about a terminal at one point in a conformance case or recording.
///
/// The reference emulator and ThrushCore both report this shape, so a checkpoint passes when the two are equal.
/// The tooling in `Tests/Fixtures/reference/conformance` reads the same fields from the reference.
package struct Checkpoint: Codable, Equatable, Sendable {
    package struct Cursor: Codable, Equatable, Sendable {
        package var row: Int
        package var column: Int
        package var visible: Bool
        package var shape: String
        package var blink: Bool
    }

    package struct Modes: Codable, Equatable, Sendable {
        package var applicationCursorKeys: Bool
        package var applicationKeypad: Bool
        package var bracketedPaste: Bool
        package var insert: Bool
        package var origin: Bool
        package var wraparound: Bool
        package var cursorBlink: Bool
        package var sendFocus: Bool
        package var synchronizedOutput: Bool
        package var mouseTracking: String
        package var mouseEncoding: String
    }

    /// One grid cell. Styles are space-separated attributes such as `fg=1 bold`, or empty for the default.
    /// `link=n` names the checkpoint's `n`th link.
    package struct Cell: Codable, Hashable, Sendable {
        package static let blank = Cell(text: "", width: 1, style: "")

        package var text: String
        package var width: Int
        package var style: String

        package init(text: String, width: Int, style: String) {
            self.text = text
            self.width = width
            self.style = style
        }

        package init(from decoder: any Decoder) throws {
            var container = try decoder.unkeyedContainer()
            self.init(text: try container.decode(String.self), width: try container.decode(Int.self),
                      style: try container.decode(String.self))
        }

        package func encode(to encoder: any Encoder) throws {
            var container = encoder.unkeyedContainer()
            try container.encode(text)
            try container.encode(width)
            try container.encode(style)
        }
    }

    /// A row without its trailing blank cells. `wrapped` means it continues the row above. `mark` is the
    /// command mark a shell left on it: `prompt`, with `erased` once a program erased it and the exit status of the
    /// command run from it, or `output`.
    package struct Line: Codable, Hashable, Sendable {
        package var wrapped: Bool
        package var mark: String?
        package var cells: [Cell]

        private enum CodingKeys: CodingKey { case wrapped, mark, cells }

        package subscript(column: Int) -> Cell { column < cells.count ? cells[column] : .blank }

        package init(wrapped: Bool, mark: String? = nil, cells: [Cell]) {
            self.wrapped = wrapped
            self.mark = mark
            self.cells = cells
        }

        /// Generated files name each line by its index in a shared pool.
        package init(from decoder: any Decoder) throws {
            if let pool = decoder.userInfo[.linePool] as? LinePool {
                let container = try decoder.singleValueContainer()
                let index = try container.decode(Int.self)
                guard pool.lines.indices.contains(index) else {
                    throw DecodingError.dataCorruptedError(in: container, debugDescription: "No pooled line \(index)")
                }
                self = pool.lines[index]
                return
            }
            let container = try decoder.container(keyedBy: CodingKeys.self)
            wrapped = try container.decode(Bool.self, forKey: .wrapped)
            mark = try container.decodeIfPresent(String.self, forKey: .mark)
            cells = try container.decode([Cell].self, forKey: .cells)
        }
    }

    package struct Screen: Codable, Equatable, Sendable {
        /// Scrolled-off rows, oldest first. Absent when the checkpoint only records the visible grid.
        package var history: [Line]?
        package var visible: [Line]
    }

    package var name: String
    package var size: [Int]
    package var cursor: Cursor
    package var buffer: String
    package var modes: Modes
    package var title: String
    /// The bytes the terminal sent back since the previous checkpoint, one character per byte.
    /// Absent in recordings, whose events carry their own replies.
    package var replies: String?
    /// How many times the bell rang since the previous checkpoint. Absent when it didn't, and in recordings.
    package var bells: Int?
    /// The notifications posted since the previous checkpoint, each as its title and body. Absent without any, and in
    /// recordings.
    package var notifications: [[String]]?
    package var active: Screen
    /// The normal screen while the alternate screen is active, as a person returns to it.
    package var normal: Screen?
    /// Each link's id and URI as `id;uri`, numbered from 1 in the order the screens above show them.
    /// Absent without links.
    package var links: [String]?
    /// Whether a command the shell started with OSC 133 is still running. Absent when none is.
    package var commandRunning: Bool?
    /// What the reference threw while processing the writes before this checkpoint. Thrush never sets it.
    package var error: String?
    /// The first cell since the previous checkpoint that Thrush's renderer would draw as another cell,
    /// because its row kept a generation that named other cells. The reference never sets it.
    package var misdrawn: Misdrawn?

    package struct Misdrawn: Codable, Equatable, Sendable {
        package var row: Int
        package var column: Int
        package var holds: Cell
        package var shows: Cell

        package init(row: Int, column: Int, holds: Cell, shows: Cell) {
            self.row = row
            self.column = column
            self.holds = holds
            self.shows = shows
        }
    }
}

extension Checkpoint {
    /// What a terminal sent between two checkpoints: replies to the program, and bells and notifications to the app.
    package struct Sent {
        var replies: [UInt8] = []
        var bells = 0
        var notifications: [TerminalNotification] = []

        static func += (sent: inout Sent, more: Sent) {
            sent.replies += more.replies
            sent.bells += more.bells
            sent.notifications += more.notifications
        }
    }

    package init(_ terminal: Terminal, name: String, includesHistory: Bool, sent: Sent? = nil) {
        let modes = terminal.modes
        self.name = name
        size = [terminal.size.columns, terminal.size.rows]
        // The reference draws a block until the program chooses, as a view does by default.
        cursor = Cursor(row: terminal.cursorRow, column: terminal.cursorColumn, visible: modes.cursorVisible,
                        shape: (modes.cursorShape ?? .block).rawValue,
                        blink: modes.cursorBlinkOverride ?? modes.cursorBlink)
        buffer = terminal.isAlternate ? "alternate" : "normal"
        self.modes = Modes(
            applicationCursorKeys: modes.applicationCursorKeys, applicationKeypad: modes.applicationKeypad,
            bracketedPaste: modes.bracketedPaste, insert: modes.insert, origin: modes.origin,
            wraparound: modes.wraparound, cursorBlink: modes.cursorBlink, sendFocus: modes.sendFocus,
            synchronizedOutput: modes.synchronizedOutput,
            mouseTracking: "\(modes.mouseTracking)", mouseEncoding: modes.mouseSGR ? "sgr" : "default")
        title = terminal.title
        var styles = Styles()
        active = Screen(rows: terminal.rows, history: includesHistory ? terminal.history : nil, in: terminal,
                        styles: &styles)
        // The normal screen as a person returns to it, which leaving the alternate screen doesn't change.
        normal = terminal.isAlternate && includesHistory
            ? Screen(rows: terminal.normalRows, history: terminal.normalHistory, in: terminal, styles: &styles) : nil
        links = styles.links.isEmpty ? nil : styles.links
        replies = sent.map { String(String.UnicodeScalarView($0.replies.map(Unicode.Scalar.init))) }
        bells = sent.flatMap { $0.bells > 0 ? $0.bells : nil }
        notifications = sent.flatMap { $0.notifications.isEmpty ? nil : $0.notifications.map { [$0.title, $0.body] } }
        commandRunning = terminal.commandRunning ? true : nil
    }

    /// Names styles as checkpoints write them. Links are numbered in the order they first appear, so
    /// checkpoints agree whatever numbers each emulator uses inside.
    struct Styles {
        private var names: [Terminal.Style: String] = [:]
        // Neighboring cells mostly share a style, so the last one named is checked first.
        private var last = (style: Terminal.Style(), name: "")
        private var numbers: [UInt32: Int] = [:]
        private(set) var links: [String] = []

        mutating func name(of style: Terminal.Style, in terminal: Terminal) -> String {
            if style == last.style { return last.name }
            if let name = names[style] {
                last = (style, name)
            } else {
                last = (style, Checkpoint.style(style, link: number(of: style, in: terminal)))
                names[style] = last.name
            }
            return last.name
        }

        private mutating func number(of style: Terminal.Style, in terminal: Terminal) -> Int? {
            guard let link = terminal.link(for: style) else { return nil }
            if let number = numbers[style.link] { return number }
            links.append("\(link.id ?? "");\(link.uri)")
            numbers[style.link] = links.count
            return links.count
        }
    }
}

extension Checkpoint.Screen {
    init(rows: [Terminal.Row], history: Terminal.History?, in terminal: Terminal, styles: inout Checkpoint.Styles) {
        self.history = history?.map { Checkpoint.Line($0, in: terminal, styles: &styles) }
        visible = rows.map { Checkpoint.Line($0, in: terminal, styles: &styles) }
    }
}

extension Checkpoint.Line {
    init(_ row: Terminal.Row, in terminal: Terminal, styles: inout Checkpoint.Styles) {
        wrapped = row.isWrapped
        mark = switch row.mark {
        case nil: nil
        case .output?: "output"
        case .prompt(let status, let erased)?:
            "prompt" + (erased ? " erased" : "") + (status == nil ? "" : row.mark?.failed == true ? " failed" : " succeeded")
        }
        cells = (0..<terminal.size.columns).map { column in
            let cell = row[column]
            return Checkpoint.Cell(text: cell.text, width: cell.width, style: styles.name(of: cell.style, in: terminal))
        }
        while cells.last == .blank { cells.removeLast() }
    }
}

extension Checkpoint.Cell {
    package init(_ cell: Terminal.Cell) {
        self.init(text: cell.text, width: cell.width, style: Checkpoint.style(cell.style))
    }
}

extension Checkpoint {
    /// The attributes in the order the reference's tooling lists them. The underline color is listed
    /// only with an underline, since it shows only then.
    static func style(_ style: Terminal.Style, link: Int? = nil) -> String {
        func color(_ color: Terminal.Color, _ kind: String) -> String? {
            switch color {
            case .default: nil
            case .indexed(let index): "\(kind)=\(index)"
            case .rgb(let red, let green, let blue): "\(kind)=#" + [red, green, blue].map(hex).joined()
            }
        }
        let underline: [String?] = switch style.underline {
        case .none: []
        case .single: ["underline", color(style.underlineColor, "underlineColor")]
        default: ["underline=\(style.underline.rawValue)", color(style.underlineColor, "underlineColor")]
        }
        let attributes: [String?] = [
            color(style.foreground, "fg"), color(style.background, "bg"), style.bold ? "bold" : nil,
            style.dim ? "dim" : nil, style.italic ? "italic" : nil,
        ] + underline + [
            style.blink ? "blink" : nil, style.inverse ? "inverse" : nil, style.invisible ? "invisible" : nil,
            style.strikethrough ? "strikethrough" : nil, style.overline ? "overline" : nil, link.map { "link=\($0)" },
        ]
        return attributes.compactMap(\.self).joined(separator: " ")
    }

    private static func hex(_ value: UInt8) -> String {
        let digits = Array("0123456789abcdef")
        return String([digits[Int(value >> 4)], digits[Int(value & 15)]])
    }
}

/// The lines a generated file's checkpoints share, which each checkpoint names by index.
package final class LinePool: Sendable {
    let lines: [Checkpoint.Line]

    /// Reads the file's pools. A cell is `[text, width, style]`, and a line is its wrap flag, 0 or 1,
    /// followed by its cells' indexes and then its mark, if it has one.
    package init(decoding data: Data) throws {
        enum Field: Decodable {
            case index(Int), mark(String)

            init(from decoder: any Decoder) throws {
                let container = try decoder.singleValueContainer()
                self = if let index = try? container.decode(Int.self) { .index(index) } else { .mark(try container.decode(String.self)) }
            }
        }
        struct Pools: Decodable {
            var cells: [Checkpoint.Cell]
            var lines: [[Field]]
        }
        let pools = try JSONDecoder().decode(Pools.self, from: data)
        lines = try pools.lines.map { line in
            var mark: String?
            var fields = line[...]
            if case .mark(let last) = fields.last { (mark, fields) = (last, fields.dropLast()) }
            let indexes = fields.compactMap { if case .index(let index) = $0 { index } else { nil } }
            guard indexes.count == fields.count, let wrapped = indexes.first,
                  indexes.dropFirst().allSatisfy(pools.cells.indices.contains) else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid pooled line \(line)"))
            }
            return Checkpoint.Line(wrapped: wrapped == 1, mark: mark, cells: indexes.dropFirst().map { pools.cells[$0] })
        }
    }

    /// A decoder that reads each checkpoint line as an index into this pool.
    package var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.userInfo[.linePool] = self
        return decoder
    }
}

extension CodingUserInfoKey {
    static let linePool = CodingUserInfoKey(rawValue: "linePool")!
}
