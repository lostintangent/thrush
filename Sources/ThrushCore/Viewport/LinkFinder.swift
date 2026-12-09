/// Finds the URLs programs print as plain text, so they open like the links programs send with OSC 8.
///
/// A URL starts at `http://` or `https://` and runs to the next space, or to a character a URL can't
/// hold unescaped, such as a quote or an angle bracket. Past ASCII, it runs through letters, marks and
/// digits of any script and ends at anything else, such as `。`, `—` or an emoji. It reads on across
/// soft-wrapped rows but never past a line break. Punctuation that ends a sentence, and a closing bracket
/// without its opener, end it too, so `(see https://x.y/z).` finds `https://x.y/z`. Text in a program's
/// link is the program's, so a URL that touches one isn't found.
///
/// A link opens only where the program meant, so a URL a program may have cut short isn't found: one
/// that runs into a border, an ellipsis or another symbol, or on the alternate screen, one that fills its
/// row without wrapping on, as when a pager or a split pane breaks a long line itself. On the normal
/// screen the terminal wraps output, so a line break after a full row is where the program ended the line.
///
/// A found URL is a link only when its ``Terminal/Link/destination`` is a web page. It has no program's link to
/// copy, so a URL in a form that only copies, such as one with a user or a Unicode host, isn't found.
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

    /// What the last call found in each line it read, known by the revisions of its soft-wrapped rows, which change
    /// with any change to their cells. A line keeps its links and their numbers until its rows change or it leaves
    /// the viewport.
    private var lines: [[UInt64]: [Found]] = [:]

    package init() {}

    /// Reads every line again, as for another terminal, whose rows' revisions count on their own. Numbers carry
    /// on, so a link held by its number never names one found later.
    package mutating func reset() { lines.removeAll() }

    /// The URLs in the `count` rows from `top` in `transcript`, where row zero is the oldest in history.
    /// A URL that starts above the viewport or ends below it is read whole, as far as a URI can run.
    package mutating func find(in transcript: Terminal, top: Int, count: Int) -> [Found] {
        let columns = transcript.size.columns
        let bottom = min(transcript.rowCount, top + count)
        let reach = Terminal.Links.uriLimit / max(1, columns) + 1
        var start = top
        while start > max(0, top - reach), transcript.row(atAbsoluteIndex: start).isWrapped { start -= 1 }
        var found: [Found] = []
        var read: [[UInt64]: [Found]] = [:]
        while start < bottom {
            var rows = [transcript.row(atAbsoluteIndex: start)]
            while start + rows.count < min(transcript.rowCount, bottom + reach) {
                let row = transcript.row(atAbsoluteIndex: start + rows.count)
                guard row.isWrapped else { break }
                rows.append(row)
            }
            let line = rows.map { $0.generation }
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
    private mutating func scan(_ rows: [Terminal.Row], from first: Int, in transcript: Terminal) -> [Found] {
        let columns = transcript.size.columns
        // Each cell's first scalar and its place. A blank cell reads as a space, and a wide cell's second
        // column is skipped.
        var scalars: [Unicode.Scalar] = []
        var places: [(row: Int, column: Int, width: Int)] = []
        for (index, row) in rows.enumerated() {
            let end = transcript.textEnd(in: first + index)
            var column = 0
            while column < end {
                let cell = row.stored(at: column)
                scalars.append(cell.scalar == 0 ? " " : Unicode.Scalar(cell.scalar)!)
                places.append((index, column, max(1, cell.width)))
                column += max(1, cell.width)
            }
        }
        var matches: [Found] = []
        let cut = transcript.isAlternate && rows[rows.count - 1].trimmedLength == columns
        urls: for range in Self.urls(in: scalars, cut: cut) {
            var uri = ""
            var runs: [LinkRun] = []
            for place in places[range] {
                let cell = rows[place.row][place.column]
                guard cell.style.link == 0 else { continue urls }
                uri += cell.text
                let end = place.column + place.width
                if let last = runs.last, last.row == place.row {
                    runs[runs.count - 1] = LinkRun(number: next, row: place.row, columns: last.columns.lowerBound..<end)
                } else {
                    runs.append(LinkRun(number: next, row: place.row, columns: place.column..<end))
                }
            }
            let link = Terminal.Link(id: nil, uri: uri)
            guard uri.utf8.count <= Terminal.Links.uriLimit, case .web = link.destination else { continue }
            matches.append(Found(number: next, link: link, runs: runs))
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
    /// bracket that text around a URL uses to set it off, or past ASCII, anything but a letter, mark or digit.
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

    /// What a character past ASCII is to a URL.
    enum Kind: UInt32 {
        /// A letter, mark or digit of any script, which a URL reads on through.
        case letter
        /// Unicode's White_Space or punctuation, which sets a URL off from the text around it.
        case separator
        /// Anything else, such as a symbol, an emoji, a format character or a private use character.
        case symbol
    }

    /// What `scalar`, past ASCII, is to a URL, from Unicode's categories. The core keeps its own table of them
    /// rather than link Unicode's, and an unassigned character reads as the run it sits in.
    static func kind(_ scalar: Unicode.Scalar) -> Kind {
        // The last run that starts at or before the scalar.
        var (low, high) = (0, kindRuns.count)
        while high - low > 1 {
            let middle = (low + high) / 2
            if kindRuns[middle] >> 2 <= scalar.value { low = middle } else { high = middle }
        }
        return Kind(rawValue: kindRuns[low] & 3)!
    }

    /// Each run in ``kindRunBytes``, with its first scalar in place of how far that is past the first scalar of the
    /// run before.
    static let kindRuns: [UInt32] = {
        var runs: [UInt32] = [], number: UInt32 = 0, first: UInt32 = 0
        for byte in kindRunBytes {
            number = number << 7 | UInt32(byte & 127)
            guard byte < 128 else { continue }
            first += number >> 2
            runs.append(first << 2 | number & 3)
            number = 0
        }
        return runs
    }()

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
