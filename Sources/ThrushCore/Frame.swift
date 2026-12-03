// A frame lays out the rows a view shows as little-endian 32-bit words, so a renderer in another
// language, such as JavaScript reading WebAssembly's memory, draws them where they are. The header
// holds where each section starts:
//
//   colors    259 colors as 0x00rrggbb: the 256 indexed colors, then the default foreground,
//             background and cursor, each the program's where it set one and the theme's otherwise.
//   rows      Two words a row: the low 32 bits of its generation, then 1 when it's wrapped.
//   cells     Six words a cell, row by row: the glyph, the foreground, background and underline
//             colors, the attributes and the link's number, or zero without one.
//   clusters  Three words for each cell whose text has combining marks: the cell's index in the
//             frame, then the offset and length of its text in the text's bytes.
//   text      UTF-8 bytes: the clusters' text, then the title.
//
// A glyph is a scalar in its low 21 bits. Bit 21 marks a wide glyph, bit 22 the cell its right
// half covers, bit 23 a combining mark with no character before it, and bit 24 a cell whose text
// is a cluster. A cell's colors are 0 for the default, 1 << 24 | index or 2 << 24 | 0xrrggbb.
// Its attributes are bold, dim, italic, blink, inverse, invisible, strikethrough and overline in
// bits 0 through 7, then the underline in bits 8 through 10, numbered as `Underline` lists them.

extension Terminal {
    package enum Frame {
        /// The header's fields, each in the word its position numbers.
        package enum Field: Int, CaseIterable {
            case version, length, columns, rows, cursorRow, cursorColumn
            /// Bit 0 when the cursor shows, its shape in bits 1 and 2 as `CursorShape` lists them,
            /// and in bits 3 and 4 a blink the program chose: 1 to blink, 2 to stay steady and 0 for
            /// the app's choice.
            case cursor
            /// Bit 0 for the alternate screen, the mouse tracking in bits 1 and 2 as `MouseTracking`
            /// lists it, and bit 3 while synchronized output holds the screen.
            case modes
            /// The rows of history above the screen, and how many of them the frame scrolled.
            case history, rowsFromBottom
            case generationLow, generationHigh
            /// The word where each section starts.
            case colorsStart, rowsStart, cellsStart, clustersStart, textStart
            case clusterCount
            /// Byte counts: the text's, then the title's place in it.
            case textLength, titleStart, titleLength
        }

        package static let version: UInt32 = 1
        package static let colorCount = 259
        package static let wordsPerRow = 2
        package static let wordsPerCell = 6
        package static let wordsPerCluster = 3
        package static let cluster: UInt32 = 1 << 24
    }

    /// Writes the frame of the rows `rowsFromBottom` rows above the bottom of the screen into
    /// `words`, replacing what it held. Reusing the same words keeps their storage, so once they're
    /// large enough each frame writes without allocating them.
    package func frame(rowsFromBottom: Int, into words: inout [UInt32]) {
        let snapshot = snapshot().viewport(rowsFromBottom: rowsFromBottom)
        let columns = snapshot.size.columns
        let rows = snapshot.rows
        func set(_ field: Frame.Field, _ value: Int) { words[field.rawValue] = UInt32(truncatingIfNeeded: value) }

        words.removeAll(keepingCapacity: true)
        words.append(contentsOf: repeatElement(0, count: Frame.Field.allCases.count))

        set(.colorsStart, words.count)
        func append(_ slot: ColorSlot) {
            let color = programColors.resolve(slot, palette: palette, cursor: cursorColor)
            words.append(UInt32(color.red) << 16 | UInt32(color.green) << 8 | UInt32(color.blue))
        }
        for index in 0...255 { append(.indexed(UInt8(index))) }
        for slot in [ColorSlot.foreground, .background, .cursor] { append(slot) }

        set(.rowsStart, words.count)
        for row in rows {
            words.append(UInt32(truncatingIfNeeded: row.generation))
            words.append(row.isWrapped ? 1 : 0)
        }

        // Cells past those a row stores are blanks in the default style, which are all zero words.
        let cellsStart = words.count
        set(.cellsStart, cellsStart)
        words.append(contentsOf: repeatElement(0, count: rows.count * columns * Frame.wordsPerCell))
        var styles: [UInt32] = []
        var clusters: [(cell: Int, text: String)] = []
        for (index, row) in rows.enumerated() {
            // Each style the row lists turns into its words once, after the default style's zeros.
            styles.removeAll(keepingCapacity: true)
            styles.append(contentsOf: repeatElement(0, count: Frame.wordsPerCell - 1))
            for style in row.styles { Frame.append(style, to: &styles) }
            let first = index * columns
            var target = words.mutableSpan
            for column in 0..<min(row.length, columns) {
                let cell = row.cells[column]
                let start = cellsStart + (first + column) * Frame.wordsPerCell
                let style = Int(cell.stylePosition) * (Frame.wordsPerCell - 1)
                target[start] = cell.glyph
                for offset in 0..<(Frame.wordsPerCell - 1) { target[start + 1 + offset] = styles[style + offset] }
            }
            if !row.clusters.isEmpty {
                for column in row.clusters.keys.sorted() where column < columns {
                    clusters.append((first + column, row.clusters[column]!))
                }
            }
        }

        set(.clustersStart, words.count)
        set(.clusterCount, clusters.count)
        var text: [UInt8] = []
        for (cell, cluster) in clusters {
            words[cellsStart + cell * Frame.wordsPerCell] |= Frame.cluster
            let start = text.count
            text.append(contentsOf: cluster.utf8)
            words.append(UInt32(cell))
            words.append(UInt32(start))
            words.append(UInt32(text.count - start))
        }
        set(.titleStart, text.count)
        set(.titleLength, title.utf8.count)
        text.append(contentsOf: title.utf8)

        set(.textStart, words.count)
        set(.textLength, text.count)
        for start in stride(from: 0, to: text.count, by: 4) {
            var word: UInt32 = 0
            for offset in 0..<min(4, text.count - start) { word |= UInt32(text[start + offset]) << (8 * offset) }
            words.append(word)
        }

        set(.version, Int(Frame.version))
        set(.length, words.count)
        set(.columns, columns)
        set(.rows, rows.count)
        set(.cursorRow, snapshot.cursorRow)
        set(.cursorColumn, snapshot.cursorColumn)
        let shape = switch snapshot.cursorShape { case .block: 0; case .underline: 1; case .bar: 2 }
        let blink = switch snapshot.cursorBlink { case nil: 0; case true?: 1; case false?: 2 }
        set(.cursor, (snapshot.cursorVisible ? 1 : 0) | shape << 1 | blink << 3)
        let tracking = switch snapshot.modes.mouseTracking { case .off: 0; case .press: 1; case .drag: 2; case .all: 3 }
        set(.modes, (snapshot.isAlternate ? 1 : 0) | tracking << 1 | (snapshot.synchronizedOutputID == nil ? 0 : 8))
        set(.history, snapshot.history.count)
        set(.rowsFromBottom, min(max(0, rowsFromBottom), snapshot.history.count))
        set(.generationLow, Int(truncatingIfNeeded: snapshot.generation & 0xffff_ffff))
        set(.generationHigh, Int(truncatingIfNeeded: snapshot.generation >> 32))
    }

    /// The link a frame's cell names by `number`, or nil when no row holds that number.
    package func link(number: UInt32) -> Link? {
        screen.links[number]
    }
}

extension Terminal.Frame {
    /// Appends a style's colors, attributes and link, in the order a cell stores them after its glyph.
    static func append(_ style: Terminal.Style, to words: inout [UInt32]) {
        var attributes = UInt32(style.underline.rawValue) << 8
        if style.bold { attributes |= 1 }
        if style.dim { attributes |= 1 << 1 }
        if style.italic { attributes |= 1 << 2 }
        if style.blink { attributes |= 1 << 3 }
        if style.inverse { attributes |= 1 << 4 }
        if style.invisible { attributes |= 1 << 5 }
        if style.strikethrough { attributes |= 1 << 6 }
        if style.overline { attributes |= 1 << 7 }
        words.append(style.foreground.bits)
        words.append(style.background.bits)
        words.append(style.underlineColor.bits)
        words.append(attributes)
        words.append(style.link)
    }
}
