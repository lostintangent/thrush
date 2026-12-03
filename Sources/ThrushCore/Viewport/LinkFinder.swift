/// Finds the URLs programs print as plain text, so they open like the links programs send with OSC 8.
///
/// A URL starts at `http://` or `https://` and runs to the next space, or to a character a URL can't
/// hold unescaped, such as a quote or an angle bracket. It reads on across soft-wrapped rows but never
/// past a line break. Punctuation that ends a sentence, and a closing bracket without its opener, end it
/// too, so `(see https://x.y/z).` finds `https://x.y/z`. Text in a program's link is the program's, so a
/// URL that touches one isn't found.
///
/// A link opens only where the program meant, so a URL a program may have cut short isn't found: one
/// that fills its row without wrapping on, as when a pager or a split pane breaks a long line itself,
/// or one that runs into a border, an ellipsis or another symbol.
///
/// It keeps only the URLs whose ``Terminal/Link/destination`` is a web page, so a URL whose host a browser
/// could read as another isn't found.
package struct LinkFinder {
    /// A URL in the viewport, with its runs on the rows in view.
    package struct Found {
        package let number: UInt32
        package let link: Terminal.Link
        package let runs: [LinkRun]

        package init(number: UInt32, link: Terminal.Link, runs: [LinkRun]) {
            (self.number, self.link, self.runs) = (number, link, runs)
        }
    }

    /// Found links take numbers from 2^31 up, past any number the program's link table gives.
    package static func isFound(_ number: UInt32) -> Bool { number >= first }
    private static let first: UInt32 = 1 << 31
    private var next = first

    /// A soft-wrapped line, known by its rows' revisions, which change with any change to their cells.
    private struct Line: Hashable {
        let columns: Int
        let revisions: [UInt64]
    }
    /// A URL in a line, with its runs on the line's rows.
    private struct Match {
        let number: UInt32
        let link: Terminal.Link
        let runs: [(row: Int, columns: Range<Int>)]
    }
    /// What the last call found in each line it read, so a line keeps its links and their numbers
    /// until its rows change or it leaves the viewport.
    private var lines: [Line: [Match]] = [:]

    package init() {}

    /// The URLs in the `count` rows from `top` in `transcript`, where row zero is the oldest in history.
    /// A URL that starts above the viewport or ends below it is read whole, as far as a URI can run.
    package mutating func find(in transcript: Terminal.Snapshot, top: Int, count: Int) -> [Found] {
        let columns = transcript.size.columns
        let bottom = min(transcript.history.count + transcript.rows.count, top + count)
        let reach = Terminal.Links.uriLimit / max(1, columns) + 1
        var start = top
        while start > max(0, top - reach), transcript.row(atAbsoluteIndex: start).isWrapped { start -= 1 }
        var found: [Found] = []
        var read: [Line: [Match]] = [:]
        while start < bottom {
            var rows = [transcript.row(atAbsoluteIndex: start)]
            while start + rows.count < min(transcript.history.count + transcript.rows.count, bottom + reach) {
                let row = transcript.row(atAbsoluteIndex: start + rows.count)
                guard row.isWrapped else { break }
                rows.append(row)
            }
            let line = Line(columns: columns, revisions: rows.map { $0.generation })
            let matches = read[line] ?? lines[line] ?? scan(rows, from: start, in: transcript)
            read[line] = matches
            for match in matches {
                let runs = match.runs.compactMap { run in
                    (0..<count).contains(start + run.row - top)
                        ? LinkRun(number: match.number, row: start + run.row - top, columns: run.columns) : nil
                }
                if !runs.isEmpty { found.append(Found(number: match.number, link: match.link, runs: runs)) }
            }
            start += rows.count
        }
        lines = read
        return found
    }

    /// Reads `rows`, which start at row `first` of `transcript`.
    private mutating func scan(_ rows: [Terminal.Row], from first: Int, in transcript: Terminal.Snapshot) -> [Match] {
        let columns = transcript.size.columns
        // Each cell's first scalar and its place. A blank cell reads as a space, and a wide cell's second
        // column is skipped.
        var scalars: [Unicode.Scalar] = []
        var places: [(row: Int, column: Int, width: Int)] = []
        for (index, row) in rows.enumerated() {
            let end = transcript.textEnd(in: first + index)
            var column = 0
            while column < end {
                let cell = row[column]
                scalars.append(cell.text.unicodeScalars.first ?? " ")
                places.append((index, column, max(1, cell.width)))
                column += max(1, cell.width)
            }
        }
        var matches: [Match] = []
        for range in Self.urls(in: scalars, cut: rows[rows.count - 1].trimmedLength == columns) {
            let cells = places[range].map { rows[$0.row][$0.column] }
            guard !cells.contains(where: { $0.style.link != 0 }) else { continue }
            let link = Terminal.Link(id: nil, uri: cells.map { $0.text }.joined())
            guard link.uri.utf8.count <= Terminal.Links.uriLimit, case .web = link.destination else { continue }
            var runs: [(row: Int, columns: Range<Int>)] = []
            for place in places[range] {
                if let last = runs.last, last.row == place.row {
                    runs[runs.count - 1].columns = last.columns.lowerBound..<(place.column + place.width)
                } else {
                    runs.append((place.row, place.column..<(place.column + place.width)))
                }
            }
            matches.append(Match(number: next, link: link, runs: runs))
            next = next == .max ? Self.first : next + 1
        }
        return matches
    }

    private static let schemes = ["https://", "http://"].map { Array($0.unicodeScalars) }

    /// Where `text` holds URLs, leaving out any a program may have cut short, including one that runs
    /// to the end of a `cut` text.
    private static func urls(in text: [Unicode.Scalar], cut: Bool) -> [Range<Int>] {
        var urls: [Range<Int>] = []
        var start = 0
        while let h = text[start...].firstIndex(of: "h") {
            guard let scheme = schemes.first(where: { text[h...].starts(with: $0) }) else {
                start = h + 1
                continue
            }
            var end = h + scheme.count
            while end < text.count, !endsURL(text[end]) { end += 1 }
            start = end
            if end < text.count ? cuts(text[end]) : cut { continue }
            while end > h + scheme.count, endsOutside(text[h..<end]) { end -= 1 }
            if end > h + scheme.count { urls.append(h..<end) }
        }
        return urls
    }

    /// Whether a URL can't hold `scalar` unescaped: a space, a character such as a quote or an angle
    /// bracket that text around a URL uses to set it off, or past ASCII, anything but a letter.
    private static func endsURL(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "\"", "<", ">", "{", "}", "|", "\\", "^", "`": true
        default: scalar.isASCII ? scalar.value <= 0x20 : kind(scalar) != .letter
        }
    }

    /// Whether a URL that stops at `scalar` may go on past it, because a program drew a border such as
    /// `|` or `│`, an ellipsis or another symbol over the rest, rather than setting it off with a space
    /// or punctuation.
    private static func cuts(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == "|" || scalar == "…" { return true }
        return !scalar.isASCII && kind(scalar) == .symbol
    }

    private enum Kind {
        case letter, space, punctuation, symbol
    }

    /// What a character past ASCII is to a URL. The core spells out the blocks of symbols and punctuation
    /// that text sets beside a URL, rather than link Unicode's tables, and reads every other character as a
    /// letter. Space is Unicode's White_Space, and punctuation its punctuation categories.
    private static func kind(_ scalar: Unicode.Scalar) -> Kind {
        if scalar.isWhiteSpace { return .space }
        switch scalar.value {
        // The punctuation among the symbol blocks below.
        case 0xA1, 0xA7, 0xAB, 0xB6, 0xB7, 0xBB, 0xBF, 0x2010...0x2027, 0x2030...0x2043, 0x2045...0x2051,
             0x2053...0x205E, 0x207D, 0x207E, 0x208D, 0x208E, 0x2308...0x230B, 0x2329, 0x232A, 0x2768...0x2775,
             0x27C5, 0x27C6, 0x27E6...0x27EF, 0x2983...0x2998, 0x29D8...0x29DB, 0x29FC, 0x29FD, 0x2E00...0x2E4F,
             0x2E52...0x2E5D, 0x3001...0x3003, 0x3008...0x3011, 0x3014...0x301F, 0x3030, 0x303D, 0x30FB, 0xFE10...0xFE19,
             0xFE30...0xFE52, 0xFE54...0xFE61, 0xFE63, 0xFE68, 0xFE6A, 0xFE6B, 0xFF01...0xFF03, 0xFF05...0xFF0A,
             0xFF0C...0xFF0F, 0xFF1A, 0xFF1B, 0xFF1F, 0xFF20, 0xFF3B...0xFF3D, 0xFF3F, 0xFF5B, 0xFF5D,
             0xFF5F...0xFF65,
             // The punctuation of Greek, Armenian, Hebrew, Arabic, Devanagari, Thai, Myanmar, Ethiopic, Khmer
             // and Mongolian sentences.
             0x37E, 0x387, 0x55A...0x55F, 0x589, 0x58A, 0x5BE, 0x5C0, 0x5C3, 0x5C6, 0x5F3, 0x5F4, 0x609, 0x60A,
             0x60C, 0x60D, 0x61B, 0x61D...0x61F, 0x66A...0x66D, 0x6D4, 0x964, 0x965, 0x970, 0xE4F, 0xE5A, 0xE5B,
             0x104A...0x104F, 0x1360...0x1368, 0x17D4...0x17D6, 0x17D8...0x17DA, 0x1800...0x180A:
            return .punctuation
        // Latin-1's letters among its symbols, and the iteration marks and numerals among CJK punctuation.
        case 0xAA, 0xB5, 0xBA, 0x3005...0x3007, 0x3021...0x3029, 0x3031...0x3035, 0x3038...0x303C:
            return .letter
        // Latin-1's symbols and C1 controls, ×, ÷, the symbol blocks from General Punctuation through
        // Miscellaneous Symbols and Arrows, CJK symbols and radicals, the private use areas that icon fonts
        // draw in, small and fullwidth forms, the byte order mark, specials such as U+FFFD, and the emoji and
        // symbol planes, legacy computing's block elements among them.
        case 0x80...0xBF, 0xD7, 0xF7, 0x2000...0x2BFF, 0x2E00...0x2FFF, 0x3000...0x303F, 0xE000...0xF8FF,
             0xFE10...0xFE6F, 0xFEFF, 0xFF01...0xFF20, 0xFF3B...0xFF40, 0xFF5B...0xFF65, 0xFFE0...0xFFFF,
             0x1F000...0x1FBFF, 0xF0000...0x10FFFF:
            return .symbol
        default:
            return .letter
        }
    }

    /// Whether a URL's last character belongs to the text around it: punctuation that ends a sentence
    /// or clause, or a closing bracket the URL doesn't open.
    private static func endsOutside(_ url: ArraySlice<Unicode.Scalar>) -> Bool {
        guard let last = url.last else { return false }
        if ".,;:!?'".unicodeScalars.contains(last) { return true }
        let opener: Unicode.Scalar? = switch last {
        case ")": "("
        case "]": "["
        default: nil
        }
        guard let opener else { return false }
        return url.count { $0 == last } > url.count { $0 == opener }
    }
}

/// A link's text on one row of the viewport.
package struct LinkRun: Equatable {
    package let number: UInt32
    package let row: Int
    package let columns: Range<Int>

    package init(number: UInt32, row: Int, columns: Range<Int>) {
        (self.number, self.row, self.columns) = (number, row, columns)
    }
}
