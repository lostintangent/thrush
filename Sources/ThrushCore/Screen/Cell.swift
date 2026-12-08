// A row stores each glyph in a 4-byte cell with its width and the position of its style in a
// short list the row keeps. Only glyphs with combining marks need a separate string.

extension Terminal {
    enum CharacterEdit { case insert, delete }

    package enum Color: Equatable, Sendable {
        case `default`, indexed(UInt8), rgb(UInt8, UInt8, UInt8)

        /// The case in the top byte and its components in the low three, so the default is zero.
        fileprivate init(bits: UInt32) {
            switch bits >> 24 {
            case 1: self = .indexed(UInt8(truncatingIfNeeded: bits))
            case 2: self = .rgb(UInt8(truncatingIfNeeded: bits >> 16), UInt8(truncatingIfNeeded: bits >> 8),
                                UInt8(truncatingIfNeeded: bits))
            default: self = .default
            }
        }

        fileprivate var bits: UInt32 {
            switch self {
            case .default: 0
            case .indexed(let index): 1 << 24 | UInt32(index)
            case .rgb(let red, let green, let blue): 2 << 24 | UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue)
            }
        }
    }

    /// How text is underlined. SGR 4 with a colon subparameter selects each one.
    package enum Underline: UInt8, Sendable {
        case none, single, double, curly, dotted, dashed
    }

    /// A style packs both colors and the rendition flags into one integer, and the underline color and
    /// link into a second, so the default style is zero and comparing two styles is a pair of compares.
    package struct Style: Hashable, Sendable {
        // The foreground in the low 26 bits, the background in the next 26, eight flags above them
        // and then the underline in three bits.
        private var bits: UInt64 = 0
        // The underline color in the low 26 bits and the link's number in the high 32.
        private var decoration: UInt64 = 0
        private static let color: UInt64 = 1 << 26 - 1
        private static let background = 26
        private static let flags = 52
        private static let underline = 60
        private static let link = 32

        package init() {}

        package var foreground: Color {
            get { Color(bits: UInt32(truncatingIfNeeded: bits & Self.color)) }
            set { bits = bits & ~Self.color | UInt64(newValue.bits) }
        }

        package var background: Color {
            get { Color(bits: UInt32(truncatingIfNeeded: bits >> Self.background & Self.color)) }
            set { bits = bits & ~(Self.color << Self.background) | UInt64(newValue.bits) << Self.background }
        }

        private subscript(bit: UInt64) -> Bool {
            get { bits & bit << Self.flags != 0 }
            set { if newValue { bits |= bit << Self.flags } else { bits &= ~(bit << Self.flags) } }
        }

        package var bold: Bool { get { self[1] } set { self[1] = newValue } }
        package var dim: Bool { get { self[2] } set { self[2] = newValue } }
        package var italic: Bool { get { self[4] } set { self[4] = newValue } }
        package var blink: Bool { get { self[8] } set { self[8] = newValue } }
        package var inverse: Bool { get { self[16] } set { self[16] = newValue } }
        package var invisible: Bool { get { self[32] } set { self[32] = newValue } }
        package var strikethrough: Bool { get { self[64] } set { self[64] = newValue } }
        package var overline: Bool { get { self[128] } set { self[128] = newValue } }

        package var underline: Underline {
            get { Underline(rawValue: UInt8(truncatingIfNeeded: bits >> Self.underline & 7)) ?? .none }
            set { bits = bits & ~(7 << Self.underline) | UInt64(newValue.rawValue) << Self.underline }
        }

        /// The default draws the underline in the text's own color.
        package var underlineColor: Color {
            get { Color(bits: UInt32(truncatingIfNeeded: decoration & Self.color)) }
            set { decoration = decoration & ~Self.color | UInt64(newValue.bits) }
        }

        /// The number of the text's link in the screen's link table, or zero without one.
        package var link: UInt32 {
            get { UInt32(truncatingIfNeeded: decoration >> Self.link) }
            set { decoration = decoration & Self.color | UInt64(newValue) << Self.link }
        }

        var isDefault: Bool { bits | decoration == 0 }

        /// SGR 0 returns every rendition to its default. The link is not a rendition, so it stays.
        mutating func resetRenditions() {
            bits = 0
            decoration &= ~Self.color
        }

        /// Erased cells use the current background color with default rendition and no link.
        var eraseStyle: Self {
            var result = Self()
            result.bits = bits & Self.color << Self.background
            return result
        }
    }

    package struct Cell: Equatable, Sendable {
        package let text: String
        /// The columns its character covers, 1 or 2 for a wide character. The column a wide character spills into
        /// holds a cell of width 0.
        package let width: Int
        package let style: Style
    }

    /// A cell is 4 bytes of plain data: its glyph in the low 23 bits and its style's position in the top 9. A blank
    /// cell in the default style is all zero bits.
    struct StoredCell: Sendable {
        static let wide: UInt32 = 1 << 21
        static let zeroWidth: UInt32 = 1 << 22
        /// The second column of a wide character, a zero-width cell with no scalar.
        static let continuation: UInt32 = zeroWidth
        /// Marks a decoded glyph that may join the character before it, though it has a width of its own: a
        /// regional indicator, a skin tone modifier or the glyph after a zero-width joiner. It also carries the
        /// zero-width flag, so it leaves a run of text and prints on its own. A stored cell never has it, so it
        /// shares a bit with the style position.
        static let mayJoin: UInt32 = 1 << 23
        /// The style position that says the cell's style is in its row's overflow, which holds the styles of a row
        /// that has used more than the other positions name.
        static let overflow: UInt32 = 511
        private static let glyphBits: UInt32 = 0x7f_ffff
        private var bits: UInt32

        init(glyph: UInt32 = 0, stylePosition: UInt32 = 0) {
            bits = glyph | stylePosition << 23
        }

        /// A scalar in the low 21 bits, with the width flags above it.
        var glyph: UInt32 { bits & Self.glyphBits }
        /// Zero is the default style, `overflow` names the row's overflow, and any other value `n` is
        /// `styles[n - 1]` in the cell's row.
        var stylePosition: UInt32 {
            get { bits >> 23 }
            set { bits = bits & Self.glyphBits | newValue << 23 }
        }
        var isEmpty: Bool { bits == 0 }

        /// A scalar with the flag for its width.
        static func glyph(_ scalar: Unicode.Scalar, width: Int) -> UInt32 {
            scalar.value | (width == 2 ? wide : (width == 0 ? zeroWidth : 0))
        }

        var scalar: UInt32 { bits & 0x1f_ffff }
        var width: Int {
            if bits & Self.wide != 0 { return 2 }
            return bits & Self.zeroWidth == 0 ? 1 : 0
        }
    }

    package struct Row: Sendable {
        package internal(set) var isWrapped = false
        /// Whether a prompt or a command's output starts on the row, as the shell marked it.
        package internal(set) var mark: CommandMark?
        package internal(set) var generation: UInt64
        var columns: Int
        // The cells written so far, with room for every column so writing never reallocates. Only
        // the cells before `length` are in use, and the columns from there on are blank in the
        // default style. Clearing a row just resets `length`. ASCII written past the stored cells is
        // appended, and a run of other text first stores blanks through the row's last column.
        var cells: [StoredCell]
        private(set) var length = 0
        // The styles the cells use other than the default. An entry can repeat, and it can stay
        // after its last cell changes until the list is compacted. Past the listed styles comes the
        // overflow, the style of each cell whose position is `StoredCell.overflow`, by column.
        private(set) var styles: [Style] = []
        var clusters: [Int: String] = [:]
        // Rows move whole when a region scrolls or history fills, and the ring indexes them. Padding a
        // row to 64 bytes, a power of two, keeps both cheaper than at the 56 its fields need.
        private let padding = 0

        init(columns: Int, generation: UInt64, style: Style = .init(), wrapped: Bool = false) {
            self.columns = columns
            self.generation = generation
            self.isWrapped = wrapped
            cells = []
            fill(with: style)
        }

        /// Makes this row equal to `Row(columns:generation:style:wrapped:)` but keeps its storage,
        /// so a recycled row takes its next line without allocating.
        mutating func clear(columns: Int, generation: UInt64, style: Style = .init(), wrapped: Bool = false) {
            self.columns = columns
            self.generation = generation
            isWrapped = wrapped
            mark = nil
            // A reader's copy that still shares the cells, styles or clusters keeps them. This row copies
            // the cells when it next writes, and its styles and clusters start over in new storage.
            length = 0
            if !styles.isEmpty { styles.removeAll(keepingCapacity: true) }
            if !clusters.isEmpty { emptyClusters() }
            fill(with: style)
        }

        // Out of line, so clearing a row without clusters stays small.
        @inline(never)
        private mutating func emptyClusters() {
            clusters.removeAll(keepingCapacity: true)
        }

        // Default blanks stay implied. A blank row in any other style stores every column.
        @inline(__always)
        private mutating func fill(with style: Style) {
            if !style.isDefault { fillColumns(with: style) }
        }

        @inline(never)
        private mutating func fillColumns(with style: Style) {
            styles.append(style)
            prepareToWrite(0..<columns)
            set(0..<columns, to: StoredCell(stylePosition: 1))
        }

        func stored(at column: Int) -> StoredCell {
            column < length ? cells[column] : StoredCell()
        }

        /// Adds the links of the styles this row holds, including any no cell uses anymore.
        func insertLinks(into links: inout Links.NumberSet) {
            for style in styles where style.link != 0 { links.insert(style.link) }
        }

        /// The style of `cell`, which the row holds at `column`.
        func style(of cell: StoredCell, at column: Int) -> Style {
            let position = Int(cell.stylePosition)
            if position == 0 { return Style() }
            return styles[position < StoredCell.overflow ? position - 1 : Self.listedStyles + column]
        }

        package subscript(column: Int) -> Cell {
            precondition((0..<columns).contains(column))
            let cell = stored(at: column)
            let text = cell.scalar == 0 ? "" : clusters[column] ?? String(Unicode.Scalar(cell.scalar)!)
            return Cell(text: text, width: cell.width, style: style(of: cell, at: column))
        }

        // A printed space or an erased cell with a background belongs to the transcript.
        var hasContent: Bool { cells[..<length].contains { !$0.isEmpty } }

        // Out of line, so the readers of a row's text share one copy.
        @inline(never)
        package var trimmedLength: Int {
            var end = length
            while end > 0 {
                let cell = cells[end - 1]
                if cell.scalar != 0 { return end - 1 + cell.width }
                end -= 1
            }
            return 0
        }

        package var text: String {
            var result = ""
            let length = trimmedLength
            result.reserveCapacity(length)
            var index = 0
            while index < length {
                let cell = stored(at: index)
                if let cluster = clusters[index] {
                    result.append(contentsOf: cluster)
                } else {
                    result.unicodeScalars.append(Unicode.Scalar(cell.scalar == 0 ? 32 : cell.scalar)!)
                }
                index += max(1, cell.width)
            }
            return result
        }

        /// Hashes the text `text` reads without building it, with trailing spaces left out as unused cells are. So a
        /// row the program draws again with the same characters hashes the same, in any style and however it was
        /// erased first.
        func hashText(into hasher: inout Hasher) {
            var end = length
            while end > 0, cells[end - 1].scalar == 0 || cells[end - 1].scalar == 32 { end -= 1 }
            hasher.combine(end)
            for column in 0..<end {
                let glyph = cells[column].glyph
                hasher.combine(glyph == 0 ? 32 : glyph)
            }
            // A dictionary's order depends on its history, so the clusters go in column order.
            guard !clusters.isEmpty else { return }
            for column in clusters.keys.sorted() where column < end {
                hasher.combine(column)
                for scalar in clusters[column]!.unicodeScalars { hasher.combine(scalar.value) }
            }
        }

        /// Puts the cells in `range` in use for the caller to write every one of them. Unused cells
        /// before the range become blanks in the default style.
        private mutating func prepareToWrite(_ range: Range<Int>) {
            extend(to: range.lowerBound)
            store(upTo: range.upperBound)
            length = max(length, range.upperBound)
        }

        /// Puts the cells before `end` in use, as blanks in the default style where they weren't.
        private mutating func extend(to end: Int) {
            if end > length { blankUnusedCells(before: end) }
        }

        /// Stores cells before `end`, as blanks where there were none.
        private mutating func store(upTo end: Int) {
            let missing = end - cells.count
            if missing > 0 { appendCells(upTo: end) { $0.append(repeating: StoredCell(), count: missing) } }
        }

        /// Appends the cells `body` writes, up to `end`, keeping room for every column.
        private mutating func appendCells(upTo end: Int, _ body: (inout OutputSpan<StoredCell>) -> Void) {
            cells.append(addingCapacity: max(columns, end) - cells.count, initializingWith: body)
        }

        // Out of line, so the checks above inline into every write.
        @inline(never)
        private mutating func blankUnusedCells(before end: Int) {
            store(upTo: end)
            set(length..<end, to: StoredCell())
            length = end
        }

        private mutating func set(_ range: Range<Int>, to cell: StoredCell) {
            var target = cells.mutableSpan
            for column in range { target[column] = cell }
        }

        /// The most styles a row lists, one for each position but the default's and the overflow's.
        private static let listedStyles = Int(StoredCell.overflow) - 1

        /// Returns the position the cells in `range` store for `style`. Text changes style far less
        /// often than it prints a cell, so the default style and the last one added cover nearly every
        /// lookup. Any other style is appended, even if an older entry matches.
        @inline(__always)
        private mutating func position(of style: Style, for range: Range<Int>) -> UInt32 {
            style.isDefault ? 0 : listedPosition(of: style, for: range)
        }

        // Out of line, so default text pays only the check above.
        @inline(never)
        private mutating func listedPosition(of style: Style, for range: Range<Int>) -> UInt32 {
            guard styles.count < Self.listedStyles else { return fullListPosition(of: style, for: range) }
            if styles.last == style { return UInt32(styles.count) }
            if styles.count == styles.capacity { makeRoomForStyle() }
            styles.append(style)
            return UInt32(styles.count)
        }

        /// A list with every position taken drops the styles no cell uses. If none can go, `style` goes
        /// in the overflow for each column in `range`, and so does each new style after it until the row
        /// is cleared, so a row that has overflowed doesn't scan its cells again. Only a row wider than
        /// the positions, painted in more styles than they name, overflows, such as an image on an
        /// ultra-wide window.
        @inline(never)
        private mutating func fullListPosition(of style: Style, for range: Range<Int>) -> UInt32 {
            if styles.count == Self.listedStyles {
                if styles.last == style { return UInt32(styles.count) }
                compactStyles()
                if styles.count < Self.listedStyles {
                    styles.append(style)
                    return UInt32(styles.count)
                }
            }
            extendOverflow(to: range.upperBound)
            for column in range { styles[Self.listedStyles + column] = style }
            return StoredCell.overflow
        }

        /// Gives the overflow an entry for each column before `end`.
        private mutating func extendOverflow(to end: Int) {
            while styles.count < Self.listedStyles + end { styles.append(Style()) }
        }

        /// A full list twice the row's width drops the styles no cell uses, so it never outgrows
        /// the row. Until then, a row's first style makes room for 8, since a row that takes one
        /// style usually takes a few, and the list doubles from there, keeping room for about the
        /// styles it uses, in history too. A row that has changed style about every other cell, as
        /// an image drawn in half blocks does, will fill its width, so its list grows straight there.
        @inline(never)
        private mutating func makeRoomForStyle() {
            if styles.count >= 2 * columns {
                compactStyles()
            } else {
                let filling = !styles.isEmpty && 2 * styles.count >= length
                let room = filling ? max(columns, 2 * styles.count) : max(8, 2 * styles.count)
                styles.reserveCapacity(min(room, 2 * columns))
            }
        }

        /// Keeps the styles that cells still use, in order, and renumbers the cells to match.
        private mutating func compactStyles() {
            withTemporaryAllocation(of: UInt32.self, capacity: styles.count + 1) { renumbered in
                renumbered.append(repeating: 0, count: styles.count + 1)
                for cell in cells[..<length] { renumbered[Int(cell.stylePosition)] = 1 }
                renumbered[0] = 0
                var kept = 0
                for position in 1..<renumbered.count where renumbered[position] != 0 {
                    styles[kept] = styles[position - 1]
                    kept += 1
                    renumbered[position] = UInt32(kept)
                }
                styles.removeLast(styles.count - kept)
                for column in 0..<length { cells[column].stylePosition = renumbered[Int(cells[column].stylePosition)] }
            }
        }

        mutating func discardClusters(in range: Range<Int>) {
            if !clusters.isEmpty {
                clusters = clusters.filter { !range.contains($0.key) }
            }
        }

        /// Blanks both halves of a wide glyph that `boundary` cuts in two, since neither half can stand
        /// alone. A replay redraws an empty cell by erasing it, so they take only the background in
        /// `style`, as erasing does. A caller looks up the position of its own style after this, because
        /// adding a style can compact the list and renumber the positions. The repair sits out of line, so
        /// the check inlines at every cut.
        @inline(__always)
        private mutating func clearWideGlyph(across boundary: Int, style: Style) {
            if boundary > 0, stored(at: boundary - 1).width == 2 { blankWideGlyph(endingAt: boundary, style: style) }
        }

        @inline(never)
        private mutating func blankWideGlyph(endingAt boundary: Int, style: Style) {
            let blank = StoredCell(stylePosition: position(of: style.eraseStyle, for: (boundary - 1)..<(boundary + 1)))
            cells[boundary - 1] = blank
            if boundary < length { cells[boundary] = blank }
            if !clusters.isEmpty { clusters.removeValue(forKey: boundary - 1) }
        }

        mutating func writeASCII(_ bytes: Span<UInt8>, at column: Int, style: Style) {
            let end = column + bytes.count
            let range = column..<end
            clearWideGlyph(across: column, style: style)
            clearWideGlyph(across: end, style: style)
            let style = position(of: style, for: range)
            discardClusters(in: range)
            extend(to: column)
            if column == cells.count {
                appendCells(upTo: end) { appended in
                    for offset in 0..<bytes.count {
                        appended.append(StoredCell(glyph: UInt32(bytes[offset]), stylePosition: style))
                    }
                }
            } else {
                store(upTo: end)
                var target = cells.mutableSpan
                for offset in 0..<bytes.count {
                    target[column &+ offset] = StoredCell(glyph: UInt32(bytes[offset]), stylePosition: style)
                }
            }
            length = max(length, end)
        }

        /// Writes a character `width` columns wide. A character of several scalars is a `cluster` that starts with
        /// `scalar`.
        mutating func write(_ scalar: Unicode.Scalar, cluster: String? = nil, at column: Int, width: Int,
                            style: Style) {
            let end = column + max(1, width)
            clearWideGlyph(across: column, style: style)
            clearWideGlyph(across: end, style: style)
            let style = position(of: style, for: column..<end)
            discardClusters(in: column..<end)
            prepareToWrite(column..<end)
            cells[column] = StoredCell(glyph: StoredCell.glyph(scalar, width: width), stylePosition: style)
            if width == 2 { cells[column + 1] = StoredCell(glyph: StoredCell.continuation, stylePosition: style) }
            if let cluster { clusters[column] = cluster }
        }

        /// Appends glyphs from `next`, at or past the cells in use, until a zero-width one or one that doesn't fit
        /// before `limit`. Returns how many it wrote.
        mutating func appendRun(_ glyphs: Span<UInt32>, from next: inout Int, at column: Int, limit: Int,
                                style: Style) -> UInt64 {
            clearWideGlyph(across: column, style: style)
            // The columns past the run aren't in use, so the run can claim them all for its style.
            let style = position(of: style, for: column..<limit)
            extend(to: column)
            store(upTo: limit)
            var target = cells.mutableSpan
            let first = next
            var end = column
            while next < glyphs.count {
                let glyph = glyphs[next]
                let width = 1 &+ Int(glyph >> 21 & 1)
                guard glyph & StoredCell.zeroWidth == 0, end &+ width <= limit else { break }
                // Every glyph writes a continuation after it, so the loop doesn't branch on width.
                // A narrow glyph's lands where the next glyph goes, or past the cells in use.
                target[min(end &+ 1, limit &- 1)] = StoredCell(glyph: StoredCell.continuation, stylePosition: style)
                target[end] = StoredCell(glyph: glyph, stylePosition: style)
                end &+= width
                next &+= 1
            }
            length = end
            return UInt64(next - first)
        }

        /// Adds a scalar to the character before `column`. Over a blank it's dropped, since there's no character
        /// to join. A scalar meets a blank only after a wide character is dropped because it doesn't fit at the last
        /// column with autowrap off.
        mutating func append(_ scalar: Unicode.Scalar, before column: Int) {
            let start = start(before: column)
            let first = stored(at: start).scalar
            guard first != 0 else { return }
            clusters[start, default: String(Unicode.Scalar(first)!)].unicodeScalars.append(scalar)
        }

        /// The column where the character that ends before `column` starts, stepping back over the second half
        /// of a wide one.
        func start(before column: Int) -> Int {
            let previous = column - 1
            return stored(at: previous).glyph == StoredCell.continuation ? max(0, previous - 1) : previous
        }

        /// The width of the character before `column` once `scalar` joins it, or nil when `scalar` starts a
        /// character of its own. A zero-width scalar joins, and a variation selector 16 widens a narrow emoji. A
        /// regional indicator joins a lone one into a flag, a skin tone modifier joins an emoji, and an emoji
        /// joins an emoji that ends in a zero-width joiner. Each of those makes a character two columns wide.
        func width(joining scalar: UInt32, width: Int, before column: Int) -> Int? {
            let isRegionalIndicator = ColumnWidth.isRegionalIndicator(scalar)
            let isSkinTone = ColumnWidth.isSkinTone(scalar)
            // Any other scalar with a width is an emoji that joins only a character ending in a joiner, which
            // takes a cluster.
            guard width == 0 || isRegionalIndicator || isSkinTone || !clusters.isEmpty && ColumnWidth.isEmoji(scalar)
            else { return nil }
            let start = start(before: column)
            let cell = stored(at: start)
            if width == 0 {
                return scalar == 0xfe0f && cell.width == 1 && ColumnWidth.isNarrowEmoji(cell.scalar) ? 2 : cell.width
            }
            let last = clusters[start].flatMap { $0.unicodeScalars.last }
            if isRegionalIndicator {
                return ColumnWidth.isRegionalIndicator(cell.scalar) && last == nil ? 2 : nil
            }
            guard ColumnWidth.isEmoji(cell.scalar) else { return nil }
            let endsWithJoiner = last == TextScanner.zeroWidthJoiner
            if isSkinTone { return endsWithJoiner ? nil : 2 }
            return endsWithJoiner ? max(cell.width, width) : nil
        }

        /// Whether the character at `column` would join the one before it if it were printed right after it. A
        /// replay ends the run of text before such a character, so it keeps a cell of its own.
        @inline(__always)
        func joinsPrevious(at column: Int) -> Bool {
            let cell = stored(at: column)
            // A character that starts with ASCII never joins the one before it.
            guard cell.scalar >= 0x80 else { return false }
            return cell.width == 0
                || column > 0 && width(joining: cell.scalar, width: cell.width, before: column) != nil
        }

        mutating func erase(_ range: Range<Int>, style: Style) {
            guard !range.isEmpty else { return }
            clearWideGlyph(across: range.lowerBound, style: style)
            clearWideGlyph(across: range.upperBound, style: style)
            fillWithBlanks(range, style: position(of: style, for: range))
        }

        /// Blanks cells without repairing a wide glyph that the range splits. `style` is a position
        /// from `position(of:)`, and zero is the default style.
        mutating func fillWithBlanks(_ range: Range<Int>, style: UInt32 = 0) {
            discardClusters(in: range)
            if style == 0, range.upperBound >= length {
                // Columns past the cells in use are default blanks already.
                length = min(length, range.lowerBound)
                return
            }
            prepareToWrite(range)
            set(range, to: StoredCell(stylePosition: style))
        }

        mutating func editCharacters(_ edit: CharacterEdit, at start: Int, count requested: Int, style: Style) {
            let count = min(requested, columns - start)
            // The edit cuts the row at its start, and where the cells it pushes past the row's end or
            // deletes end.
            clearWideGlyph(across: start, style: style)
            clearWideGlyph(across: edit == .insert ? columns - count : start + count, style: style)
            switch edit {
            case .insert:
                // The cells pushed past the row's end come around to the start of the edit and are blanked there.
                rotate(start..<columns, by: count)
                let blanks = start..<(start + count)
                fillWithBlanks(blanks, style: position(of: style, for: blanks))
            case .delete:
                // The deleted cells come around to the row's end and are blanked there.
                rotate(start..<columns, by: -count)
                let blanks = (columns - count)..<columns
                fillWithBlanks(blanks, style: position(of: style, for: blanks))
            }
        }

        /// Rotates the cells in `range`, with their clusters and overflow, toward the row's end by
        /// `offset`, or toward its start when it's negative. The cells keep their style positions.
        private mutating func rotate(_ range: Range<Int>, by offset: Int) {
            extend(to: range.upperBound)
            cells.rotate(range, by: offset)
            let count = range.count
            func moved(_ column: Int) -> Int { range.lowerBound + (column - range.lowerBound + offset % count + count) % count }
            if styles.count > Self.listedStyles {
                // Only a row that has overflowed gets here, so its overflow moves one style at a time.
                extendOverflow(to: range.upperBound)
                let overflow = styles
                for column in range { styles[Self.listedStyles + moved(column)] = overflow[Self.listedStyles + column] }
            }
            guard !clusters.isEmpty else { return }
            var rotated: [Int: String] = [:]
            for (column, text) in clusters { rotated[range.contains(column) ? moved(column) : column] = text }
            clusters = rotated
        }

        /// Copies cells and their clusters from another row as reflow rewraps a line.
        /// Their styles join this row's list.
        mutating func copy(_ range: Range<Int>, from source: Self, to start: Int) {
            guard !range.isEmpty else { return }
            prepareToWrite(start..<(start + range.count))
            for offset in 0..<range.count {
                let column = range.lowerBound + offset
                var cell = source.stored(at: column)
                let to = start + offset
                cell.stylePosition = position(of: source.style(of: cell, at: column), for: to..<(to + 1))
                cells[to] = cell
            }
            discardClusters(in: start..<(start + range.count))
            for (index, text) in source.clusters where range.contains(index) {
                clusters[start + index - range.lowerBound] = text
            }
        }

        /// Changes the row's width. A narrower row stops using the cells past its end but keeps their
        /// storage, which the rows a resize started from still share, and a wide glyph it cuts in two
        /// becomes a blank with the glyph's background. Out of line, so every resize shares one copy.
        @inline(never)
        mutating func truncate(to width: Int) {
            columns = width
            length = min(length, width)
            if !clusters.isEmpty { clusters = clusters.filter { $0.key < width } }
            let last = stored(at: width - 1)
            if last.width == 2 {
                let blank = (width - 1)..<width
                fillWithBlanks(blank, style: position(of: style(of: last, at: width - 1).eraseStyle, for: blank))
            }
        }
    }
}
