// The screen every control function is written in: text prints, the cursor moves, rows scroll,
// cells shift and cells or rows are erased. A circular row index lets the normal screen scroll a
// line into history without shifting every remaining visible row.

extension Terminal {
    /// The rows above the screen, oldest first. They turn in a ring of at most `limit` rows, so once it's full, each
    /// row that scrolls in evicts the oldest.
    package struct History: RandomAccessCollection, Sendable {
        // The ring's slots live in pages, so the first append after a reader's copy copies one page and the list
        // of pages rather than every row. The page that appends write to is held apart in `open`, with an empty array in
        // its place, so an append checks one array for sharing, as a flat ring would.
        private static let pageShift = 8, pageSize = 1 << pageShift
        private var pages: [[Row]] = []
        private var open: [Row] = []
        private var openIndex = 0
        private var head = 0
        package private(set) var count = 0
        /// The most rows history keeps. The alternate screen keeps none.
        package let limit: Int
        /// How many rows history has dropped, so a row's index plus this count stays comparable from one copy
        /// of the terminal to the next. It wraps rather than overflow, as it can after 2^31 rows where `Int` has
        /// 32 bits, so compare two counts only by their difference.
        package private(set) var evictedRows = 0
        /// The oldest rows, which came from a previous shell. Scrolling or ED 3 evicts them through the
        /// same ring as the current shell's rows.
        private(set) var previousShellCount = 0

        init(limit: Int) { self.limit = limit }

        /// Keeps the newest `limit` rows. Popping a row moves it rather than copying it, so the rows pass through
        /// `newestFirst` on their way into pages.
        init(_ rows: consuming [Row], limit: Int, evictedRows: Int = 0, previousShellCount: Int = 0) {
            self.limit = limit
            count = Swift.min(rows.count, limit)
            let evicted = rows.count - count
            self.evictedRows = evictedRows &+ evicted
            self.previousShellCount = Swift.max(0, previousShellCount - evicted)
            var newestFirst: [Row] = []
            newestFirst.reserveCapacity(count)
            for _ in 0..<count { newestFirst.append(rows.removeLast()) }
            while !newestFirst.isEmpty {
                var page: [Row] = []
                page.reserveCapacity(Self.pageSize)
                while page.count < Self.pageSize, let row = newestFirst.popLast() { page.append(row) }
                pages.append(page)
            }
            if !pages.isEmpty {
                openIndex = pages.count - 1
                swap(&open, &pages[openIndex])
            }
        }

        /// The rows this shell added, which a taller grid can pull back onto the screen.
        package var currentShellCount: Int { count - previousShellCount }

        package var startIndex: Int { 0 }
        package var endIndex: Int { count }
        package subscript(index: Int) -> Row {
            let (page, offset) = slot(of: index)
            return page == openIndex ? open[offset] : pages[page][offset]
        }

        /// Sets a row's command mark, since a command's end marks its prompt, which can be here by then.
        mutating func mark(_ index: Int, as mark: CommandMark?, generation: UInt64) {
            func set(_ row: inout Row) {
                row.mark = mark
                row.generation = generation
            }
            let (page, offset) = slot(of: index)
            if page == openIndex { set(&open[offset]) } else { set(&pages[page][offset]) }
        }

        @inline(__always)
        private func slot(of index: Int) -> (page: Int, offset: Int) {
            precondition(indices.contains(index))
            var slot = head + index
            if slot >= count { slot -= count }
            return (slot >> Self.pageShift, slot & (Self.pageSize - 1))
        }

        /// Moves the rows out, oldest first, and leaves history empty, so a resize rebuilds history from
        /// them without copying each row.
        mutating func removeRows() -> [Row] {
            if !pages.isEmpty { swap(&open, &pages[openIndex]) }
            var newestFirst: [Row] = [], rows: [Row] = []
            newestFirst.reserveCapacity(count)
            rows.reserveCapacity(count)
            while var page = pages.popLast() {
                while let row = page.popLast() { newestFirst.append(row) }
            }
            while let row = newestFirst.popLast() { rows.append(row) }
            rows.rotate(rows.indices, by: -head)
            (open, openIndex, head, count, previousShellCount) = ([], 0, 0, 0, 0)
            return rows
        }

        /// Cleared rows count as evicted, so absolute positions stay comparable from one copy to the next.
        mutating func removeAll() { self = History([], limit: limit, evictedRows: evictedRows &+ count) }

        /// Moves `row` into history and leaves in its place a row the caller can clear and reuse.
        /// Once history is full, that's the oldest row, which this append evicts.
        mutating func append(_ row: inout Row) {
            // An empty ring is never full, so a history that keeps no rows grows, which drops each row.
            guard count == limit, head < count else { return grow(with: &row) }
            evictedRows &+= 1
            previousShellCount = Swift.max(0, previousShellCount - 1)
            // The ring is full only from slot 0 on, so the open page changes as `head` starts each page.
            if head & (Self.pageSize - 1) == 0 { open(page: head >> Self.pageShift) }
            swap(&row, &open[head & (Self.pageSize - 1)])
            head += 1
            if head == limit { head = 0 }
        }

        /// Until history is full, it keeps each row and the caller gets a new one. Out of line, so the
        /// full ring's swap stays small enough to inline into every scroll.
        @inline(never)
        private mutating func grow(with row: inout Row) {
            // A history that keeps no rows drops each one, and the caller clears it for reuse.
            guard limit > 0 else {
                evictedRows &+= 1
                return
            }
            // The open page is the last, and once it's full a new one opens after it.
            if count & (Self.pageSize - 1) == 0 {
                if !pages.isEmpty { swap(&open, &pages[openIndex]) }
                pages.append([])
                openIndex = pages.count - 1
                open.reserveCapacity(Self.pageSize)
            }
            open.append(row)
            count += 1
            row = Row(columns: row.columns, generation: row.generation)
        }

        /// Puts the open page back in its place and opens `page`, once every 256 appends.
        @inline(never)
        private mutating func open(page: Int) {
            guard page != openIndex else { return }
            swap(&open, &pages[openIndex])
            swap(&open, &pages[page])
            openIndex = page
        }
    }

    /// What DECSC and its equivalents save, and DECRC restores. Each buffer keeps its own.
    struct SavedCursor: Equatable, Sendable {
        var row = 0  // Absolute within this shell, including its own history.
        var column = 0
        var pen = Style()
        var characterSet = CharacterSet.ascii
    }

    /// The columns where HT stops, one entry for each column and one for the pending wrap, where HTS can
    /// set a stop that a wider screen keeps. Each buffer starts with a stop every eight columns.
    struct TabStops: Sendable, Equatable {
        private static let interval = 8
        private var stops: [Bool]
        private var columns: Int { stops.count - 1 }

        init(columns: Int) {
            stops = Array(repeating: false, count: columns + 1)
            for column in stride(from: 0, to: columns, by: Self.interval) { stops[column] = true }
        }

        subscript(column: Int) -> Bool { stops[column] }

        mutating func set(_ column: Int, _ isStop: Bool = true) { stops[column] = isStop }

        mutating func removeAll() { stops = Array(repeating: false, count: stops.count) }

        /// A resize keeps the stops up to the new pending wrap and continues the default interval from the
        /// last of them up to the margin.
        mutating func resize(to columns: Int) {
            let start = previous(before: min(columns + 1, stops.count))
            stops.removeLast(max(0, stops.count - columns - 1))
            stops += repeatElement(false, count: columns + 1 - stops.count)
            for column in stride(from: start, to: columns, by: Self.interval) { stops[column] = true }
        }

        /// Without a later stop, the cursor stops at the right margin.
        func next(after column: Int) -> Int {
            stops[(column + 1)..<columns].firstIndex(of: true) ?? columns - 1
        }

        /// Without an earlier stop, the cursor stops at the left margin.
        func previous(before column: Int) -> Int {
            stops[..<column].lastIndex(of: true) ?? 0
        }
    }

    /// A rotating viewport makes the usual full-height scroll O(1), however long history is.
    struct Buffer: Sendable {
        var size: Size
        var rows: [Row]
        var head = 0
        var history: History
        var row = 0
        var column = 0
        var saved = SavedCursor()
        var tabs: TabStops
        var scrollRegion: ClosedRange<Int>
        let alternate: Bool
        var keyboard = KeyboardStack()

        init(size: Size, historyLimit: Int = 0, alternate: Bool = false, generation: UInt64 = 0, style: Style = .init(),
             rows: Int? = nil) {
            self.size = size
            self.alternate = alternate
            history = History(limit: historyLimit)
            let blank = Row(columns: size.columns, generation: generation, style: style)
            self.rows = Array(repeating: blank, count: rows ?? size.rows)
            tabs = TabStops(columns: size.columns)
            scrollRegion = 0...(size.rows - 1)
        }

        func index(of row: Int) -> Int {
            let offset = head + row
            return offset >= rows.count ? offset - rows.count : offset
        }

        var visible: [Row] {
            var visible = rows
            visible.rotate(visible.indices, by: -head)
            return visible
        }

        /// Moves the rows in `region` up and clears the rows that arrive at its bottom. With `intoHistory`, the
        /// rows leaving the top of the screen go to history, though the alternate screen keeps none. `wrapped`
        /// marks the arriving rows as continuing the line above them, as a wrap does.
        ///
        /// Rows are recycled rather than allocated. The whole screen turns by moving the ring's head, so its
        /// top row becomes its bottom row, and a smaller region rotates its rows within the ring.
        mutating func scroll(_ region: ClosedRange<Int>, up count: Int, style: Style, intoHistory: Bool,
                             wrapped: Bool, generation: UInt64) {
            let count = min(count, region.count)
            let intoHistory = intoHistory && !alternate && region.lowerBound == 0
            if region.count == size.rows {
                for _ in 0..<count {
                    if intoHistory { history.append(&rows[head]) }
                    rows[head].clear(columns: size.columns, generation: generation, style: style, wrapped: wrapped)
                    head = index(of: 1)
                }
                return
            }
            if intoHistory {
                for row in 0..<count { history.append(&rows[index(of: row)]) }
            }
            rotate(region, by: -count)
            let end = region.upperBound + 1
            for row in (end - count)..<end {
                rows[index(of: row)].clear(columns: size.columns, generation: generation, style: style, wrapped: wrapped)
            }
        }

        /// Moves the rows in `region` down and clears the rows that arrive at its top.
        mutating func scroll(_ region: ClosedRange<Int>, down count: Int, style: Style, generation: UInt64) {
            let count = min(count, region.count)
            if region.count == size.rows {
                for _ in 0..<count {
                    head = index(of: size.rows - 1)
                    rows[head].clear(columns: size.columns, generation: generation, style: style)
                }
                return
            }
            rotate(region, by: count)
            for row in region.lowerBound..<(region.lowerBound + count) {
                rows[index(of: row)].clear(columns: size.columns, generation: generation, style: style)
            }
        }

        /// Moves the rows in `region` down by `offset`, or up when it's negative, and wraps the rows pushed
        /// past one margin around to the other, where scrolling clears them.
        private mutating func rotate(_ region: ClosedRange<Int>, by offset: Int) {
            if head + region.lowerBound < rows.count, head + region.upperBound >= rows.count {
                // The region crosses the end of the ring, so put the rows back in screen order first.
                rows.rotate(rows.indices, by: -head)
                head = 0
            }
            let first = index(of: region.lowerBound)
            rows.rotate(first..<(first + region.count), by: offset)
        }

        /// Sets whether a row continues the line above it, and marks the row changed only when it does.
        mutating func setWrapped(_ wrapped: Bool, at row: Int, generation: UInt64) {
            let index = index(of: row)
            guard rows[index].isWrapped != wrapped else { return }
            rows[index].isWrapped = wrapped
            rows[index].generation = generation
        }
    }

    /// The grid every control function is written in. Text prints, the cursor moves, rows scroll, cells
    /// shift within rows and cells or rows are erased. Everything else is state the functions set and read.
    package struct Screen: Sendable {
        private(set) var active: Buffer
        /// The screen that isn't showing. While the normal screen shows, the alternate one has no rows, since each
        /// visit starts it blank, but the cursor it saved and its keyboard flags last from one visit to the next.
        private(set) var inactive: Buffer
        // Both buffers and every shell in history share one table, so a style's link means the same
        // wherever its row goes.
        private(set) var links = Links()
        /// The newest row's generation.
        private var generation: UInt64 = 0
        private(set) var resets: UInt64 = 0

        var row: Int { active.row }
        var column: Int { active.column }
        var size: Size { active.size }
        var isAlternate: Bool { active.alternate }
        var normal: Buffer { isAlternate ? inactive : active }

        /// The rows LF, IND and RI scroll at its margins, and that IL, DL, SU, SD and the column edits act on.
        var scrollRegion: ClosedRange<Int> {
            get { active.scrollRegion }
            set { active.scrollRegion = newValue }
        }

        var tabs: TabStops {
            get { active.tabs }
            set { active.tabs = newValue }
        }

        var keyboard: KeyboardStack {
            get { active.keyboard }
            set { active.keyboard = newValue }
        }

        /// What DECSC saved, with its row on the screen. The buffer keeps the row within the shell's lines,
        /// so a restore follows the text as it scrolls. Without a save, it's the top left in the default style.
        var saved: SavedCursor {
            get {
                var saved = active.saved
                saved.row -= active.history.currentShellCount
                return saved
            }
            set {
                active.saved = newValue
                active.saved.row += active.history.currentShellCount
            }
        }

        init(size: Size, historyLimit: Int, generation: UInt64 = 0) {
            self.generation = generation
            active = Buffer(size: size, historyLimit: historyLimit, generation: generation)
            inactive = Buffer(size: size, alternate: true, rows: 0)
        }

        /// Leaves a reader's copy only what reading needs: the rows in order in an array of their own rather than
        /// the ring the screen turns, so the reader takes them whole, and the links without the bookkeeping that
        /// numbers new ones.
        mutating func keepForReading() {
            (active.rows, active.head) = (active.visible, 0)
            links = links.linksOnly
        }

        /// A blank screen for a new shell, with the previous shells above it in history, and the current one's lines too
        /// when it has ended.
        func startingShell(at size: Size, historyLimit: Int, includingCurrentShell: Bool) -> Self {
            let normal = normal, history = normal.history
            var previousShells = includingCurrentShell ? Array(history) : Array(history.prefix(history.previousShellCount))
            if includingCurrentShell {
                // Keep blank lines within the shell's output and omit unused space below it.
                let rows = normal.visible
                if let last = rows.lastIndex(where: { $0.hasContent || $0.isWrapped }) { previousShells += rows[...last] }
            }
            var next = Self(size: size, historyLimit: historyLimit, generation: generation &+ 1)
            next.links = links
            next.resets = resets
            let count = previousShells.count
            next.active.history = History(consume previousShells, limit: historyLimit, evictedRows: history.evictedRows,
                                          previousShellCount: count)
            if size != normal.size {
                // The lines rewrap above a blank screen of the old size.
                var rewrapped = Buffer(size: normal.size)
                rewrapped.history = next.active.history
                rewrapped.resize(to: size, keepingRowsAbove: 0, generation: &next.generation)
                next.active.history = rewrapped.history
            }
            return next
        }

        /// Returns the number that styles store for `link`, or zero when the table has no room for it.
        /// From time to time the table first frees the numbers that no row or `pen` holds.
        mutating func number(for link: Link, pen: Style) -> UInt32 {
            if links.needsSweep(before: link) { links.sweep(keeping: linksInUse(pen: pen)) }
            return links.number(for: link)
        }

        private func linksInUse(pen: Style) -> Links.NumberSet {
            var used = Links.NumberSet(through: links.entries.count)
            used.insert(pen.link)
            for buffer in [active, inactive] {
                for row in buffer.history { row.insertLinks(into: &used) }
                for row in buffer.rows { row.insertLinks(into: &used) }
            }
            return used
        }

        /// A row on the screen, for the functions that read its cells or whether it continues a line.
        subscript(row row: Int) -> Row {
            precondition((0..<size.rows).contains(row))
            return active.rows[active.index(of: row)]
        }

        /// Shows the normal buffer as it was, for a copy that reads it while the alternate buffer shows. Writing to the
        /// copy isn't supported.
        mutating func showNormalForReading() {
            if isAlternate { swap(&active, &inactive) }
        }

        mutating func setAlternate(_ enabled: Bool, pen: Style = .init()) {
            guard enabled != isAlternate else { return }
            let row = active.row
            let column = active.column
            if enabled {
                generation &+= 1
                var alternate = Buffer(size: size, alternate: true, generation: generation, style: pen.eraseStyle)
                alternate.saved = inactive.saved
                alternate.keyboard = inactive.keyboard
                inactive = alternate
            }
            swap(&active, &inactive)
            if !enabled { inactive.rows = [] }
            active.row = row
            active.column = column
        }

        /// RIS starts over on a blank normal screen without history. The fresh rows' generation is newer
        /// than any drawn before.
        mutating func reset() {
            let resets = resets &+ 1
            self = Self(size: size, historyLimit: normal.history.limit, generation: generation &+ 1)
            self.resets = resets
        }

        mutating func emptyKeyboards() {
            active.keyboard = KeyboardStack()
            inactive.keyboard = KeyboardStack()
        }

        /// Changes a row and gives it a generation of its own, so a renderer draws it again.
        @inline(__always)
        private mutating func change(_ row: Int, _ body: (inout Row) -> Void) {
            generation &+= 1
            let index = active.index(of: row)
            body(&active.rows[index])
            active.rows[index].generation = generation
        }

        // MARK: Print

        /// Prints a run of ASCII with autowrap on and insert mode off.
        mutating func print(_ ascii: Span<UInt8>, pen: Style) {
            var offset = 0
            while offset < ascii.count {
                if column >= size.columns { wrap(pen: pen) }
                let column = column, count = min(ascii.count - offset, size.columns - column)
                let segment = ascii.extracting(offset..<(offset + count))
                change(row) { $0.writeASCII(segment, at: column, style: pen) }
                active.column += count
                offset += count
            }
        }

        /// Prints glyphs that carry their widths, with autowrap on and insert mode off.
        mutating func print(_ glyphs: Span<UInt32>, pen: Style, joinsPrevious: inout Bool) {
            var next = 0
            while next < glyphs.count {
                let column = column, columns = size.columns
                let glyph = StoredCell(glyph: glyphs[next])
                let width = glyph.width
                if width > 0, column + width <= columns, column >= self[row: row].length {
                    change(row) { $0.appendRun(glyphs, from: &next, at: column, limit: columns, style: pen) }
                    active.column = self[row: row].length
                    joinsPrevious = true
                } else if width > 0 {
                    place(Unicode.Scalar(glyph.scalar)!, width: width, pen: pen, wraparound: true, insert: false)
                    joinsPrevious = true
                    next += 1
                } else {
                    // Only a glyph the parser decodes as zero width may join the character before it, and some have a
                    // width of their own.
                    let scalar = Unicode.Scalar(glyph.scalar)!, width = ColumnWidth.of(scalar)
                    if joinsPrevious, column > 0, width == 0, scalar != "\u{fe0f}" {
                        // A combining mark joins the character before the cursor and leaves its width.
                        change(row) { $0.append(scalar, before: column) }
                    } else {
                        print(scalar, width: width, pen: pen, wraparound: true, insert: false,
                              joinsPrevious: joinsPrevious)
                        joinsPrevious = width > 0 || joinsPrevious
                    }
                    next += 1
                }
            }
        }

        /// Prints one scalar. When `joinsPrevious`, a scalar that joins the character before the cursor adds to it.
        /// Out of line, so its callers share one copy.
        @inline(never)
        mutating func print(_ scalar: Unicode.Scalar, width: Int, pen: Style, wraparound: Bool, insert: Bool,
                            joinsPrevious: Bool = true) {
            if joinsPrevious, column > 0,
               let joined = self[row: row].width(joining: scalar.value, width: width, before: column) {
                return join(scalar, width: joined, pen: pen, wraparound: wraparound, insert: insert)
            }
            place(scalar, width: width, pen: pen, wraparound: wraparound, insert: insert)
        }

        /// Adds a scalar to the character before the cursor, which then takes `width` columns. A character that
        /// widens is printed again in its place as a wide one. At the last column it wraps, or without autowrap
        /// it doesn't fit, and it stays as it was without the scalar.
        private mutating func join(_ scalar: Unicode.Scalar, width: Int, pen: Style, wraparound: Bool,
                                   insert: Bool) {
            let column = column
            let start = self[row: row].start(before: column)
            let character = self[row: row].stored(at: start)
            let widens = width > character.width
            guard !widens || start + width <= size.columns || wraparound else { return }
            change(row) { $0.append(scalar, before: column) }
            guard widens else { return }
            let cluster = self[row: row].clusters[start]
            // In insert mode the narrow character leaves its cell first, so the row shifts one more column.
            if insert { change(row) { $0.shift(from: start, by: -1, style: pen) } }
            active.column = start
            place(Unicode.Scalar(character.scalar)!, cluster: cluster, width: width, pen: pen, wraparound: wraparound,
                  insert: insert)
        }

        /// Prints a character in a cell of its own at the cursor. A character of several scalars is a `cluster`
        /// that starts with `scalar`. Out of line, so its callers share one copy.
        @inline(never)
        private mutating func place(_ scalar: Unicode.Scalar, cluster: String? = nil, width: Int, pen: Style,
                                    wraparound: Bool, insert: Bool) {
            // A standalone combining mark occupies a cell of width zero, and wraps and moves the cursor as a
            // narrow character does.
            let advance = max(1, width)
            if column + advance > size.columns {
                if wraparound {
                    if column < size.columns { erase(column..<size.columns, inRow: row, style: pen.eraseStyle) }
                    wrap(pen: pen)
                } else {
                    // Without autowrap, each character replaces the last column. A wide one doesn't fit there.
                    active.column = size.columns - 1
                    if width == 2 { return }
                }
            }
            let column = column
            change(row) {
                if insert { $0.shift(from: column, by: width, style: pen) }
                $0.write(scalar, cluster: cluster, at: column, width: width, style: pen)
            }
            active.column += advance
        }

        /// Text that reaches the right margin continues at the start of the next row, which continues this
        /// row's line. At the bottom margin the region scrolls up, and below the region the last row stays.
        private mutating func wrap(pen: Style) {
            generation &+= 1
            active.column = 0
            if row == scrollRegion.upperBound {
                active.scroll(scrollRegion, up: 1, style: pen.eraseStyle, intoHistory: true, wrapped: true,
                              generation: generation)
            } else {
                active.row = min(row + 1, size.rows - 1)
                active.setWrapped(true, at: row, generation: generation)
            }
        }

        // MARK: Move

        /// Puts the cursor on a cell, clamped to the screen. Clamping the column to the last one ends a pending wrap.
        mutating func move(toRow row: Int, column: Int) {
            active.row = min(max(0, row), size.rows - 1)
            active.column = min(max(0, column), size.columns - 1)
        }

        /// Moves the cursor to a row, clamped to the screen, and keeps its column, so a pending wrap survives.
        mutating func move(toRow row: Int) {
            active.row = min(max(0, row), size.rows - 1)
        }

        /// Moves the cursor along its row. Past the last column it stops at the pending wrap.
        mutating func move(toColumn column: Int) {
            active.column = min(max(0, column), size.columns)
        }

        // MARK: Scroll

        /// Moves the rows of a range up by `count` and blanks the rows that arrive at its bottom in `style`.
        /// With `intoHistory`, the rows leaving the top of the screen go to history instead of away.
        mutating func scroll(_ rows: ClosedRange<Int>, up count: Int, style: Style, intoHistory: Bool = false) {
            generation &+= 1
            active.scroll(rows, up: count, style: style, intoHistory: intoHistory, wrapped: false, generation: generation)
        }

        /// Moves the rows of a range down by `count` and blanks the rows that arrive at its top in `style`.
        mutating func scroll(_ rows: ClosedRange<Int>, down count: Int, style: Style) {
            generation &+= 1
            active.scroll(rows, down: count, style: style, generation: generation)
        }

        // MARK: Shift

        /// Moves a row's cells from `column` on toward its end by `offset`, where those pushed past it go, or when it's
        /// negative, back over the cells at `column`. The cells that open up become blanks in `style`.
        mutating func shift(inRow row: Int, from column: Int, by offset: Int, style: Style) {
            change(row) { $0.shift(from: column, by: offset, style: style) }
        }

        // MARK: Erase

        /// Blanks cells in a row in `style`, clipped to the row.
        mutating func erase(_ columns: Range<Int>, inRow row: Int, style: Style) {
            let columns = columns.clamped(to: 0..<size.columns)
            change(row) { $0.erase(columns, style: style) }
        }

        /// Replaces whole rows with blanks in `style`, each starting a new line.
        mutating func erase(rows: Range<Int>, style: Style) {
            generation &+= 1
            for row in rows {
                active.rows[active.index(of: row)].clear(columns: size.columns, generation: generation, style: style)
            }
        }

        /// Empties history and leaves the screen as it is. The saved cursor keeps its row on the screen,
        /// and one saved on a row that scrolled into history moves to the top.
        mutating func eraseHistory() {
            active.saved.row = max(0, active.saved.row - active.history.currentShellCount)
            active.history.removeAll()
        }

        // MARK: State

        /// Makes a row start a new line rather than continue the one above it.
        mutating func startLine(at row: Int) {
            generation &+= 1
            active.setWrapped(false, at: row, generation: generation)
        }

        /// Sets or clears a row's command mark, counting rows from the oldest in history.
        mutating func mark(_ row: Int, as mark: CommandMark?) {
            let history = active.history.count
            if row < history {
                generation &+= 1
                active.history.mark(row, as: mark, generation: generation)
            } else {
                change(row - history) { $0.mark = mark }
            }
        }

        /// Keeps `prompt` rows above the active screen's cursor as they are, with the cursor's line.
        mutating func resize(to size: Size, keepingRowsAbove prompt: Int) {
            guard size != active.size else { return }
            active.resize(to: size, keepingRowsAbove: prompt, generation: &generation)
            inactive.resize(to: size, keepingRowsAbove: 0, generation: &generation)
        }

        /// Leaves both buffers only the history a resize to `size` can bring onto their screens.
        mutating func keepHistoryForScreen(resizingTo size: Size) {
            active.keepHistoryForScreen(resizingTo: size)
            inactive.keepHistoryForScreen(resizingTo: size)
        }
    }
}
