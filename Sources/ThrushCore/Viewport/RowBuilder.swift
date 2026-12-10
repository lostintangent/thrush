/// What a glyph's tile in the atlas shows: a cluster's text in its columns and face, or a box-drawing character
/// drawn to fill a cell `width` pixels wide. Every tile is a row tall.
///
/// Text's tile spans its room: its columns, and one more when the cell after them is blank, so a glyph wider than
/// its cells, such as an emoji a program counts as one column, can draw across that cell whole.
package enum GlyphKey: Hashable {
    case text(String, columns: Int, room: Int, bold: Bool, italic: Bool)
    case box(Unicode.Scalar, width: Int)

    // Text keys are the same when their bytes are, so comparing them needs none of Unicode's normalization tables.
    package static func == (a: GlyphKey, b: GlyphKey) -> Bool {
        switch (a, b) {
        case let (.text(text, columns, room, bold, italic),
                  .text(other, otherColumns, otherRoom, otherBold, otherItalic)):
            text.utf8.elementsEqual(other.utf8) && columns == otherColumns && room == otherRoom && bold == otherBold
                && italic == otherItalic
        case let (.box(character, width), .box(other, otherWidth)): character == other && width == otherWidth
        default: false
        }
    }

    package func hash(into hasher: inout Hasher) {
        switch self {
        case .text(let text, let columns, let room, let bold, let italic):
            for byte in text.utf8 { hasher.combine(byte) }
            hasher.combine(columns)
            hasher.combine(room)
            hasher.combine(bold)
            hasher.combine(italic)
        case .box(let character, let width):
            hasher.combine(character)
            hasher.combine(width)
        }
    }

    /// The tile's width in pixels. Text takes its room's advance, as ``width(of:in:)`` rounds it.
    package func width(in metrics: GridMetrics) -> Int {
        switch self {
        case .text(_, _, let room, _, _): Self.width(of: room, in: metrics)
        case .box(_, let width): width
        }
    }

    /// The pixels `columns` of text take: their advance rounded up, so the last column's ink stays whole.
    package static func width(of columns: Int, in metrics: GridMetrics) -> Int {
        max(1, Int((metrics.advancePixels * Double(columns)).rounded(.up)))
    }
}

/// How a cell shows the link its text belongs to.
package enum LinkMark: Hashable {
    case none
    /// A quiet dashed underline, unless the program underlines the text itself.
    case resting
    /// A solid underline in the text's full ink, as under the pointer with ⌘ held.
    case engaged
    /// Engaged, with a wash over the cell while a finger or click holds the link down.
    case pressed
    /// Out of the grid while a copy of the link is lifted into its menu. Like concealed text, the cell
    /// keeps its background, selection and cursor.
    case lifted
}

/// The links on one row that its cells' styles don't name: the addresses found in its text, and the
/// columns of the engaged link.
package struct RowLinks: Hashable {
    package var found: [Range<Int>]
    package var engaged: [Range<Int>]
    /// How the engaged link's columns show.
    package var engagedMark: LinkMark
    /// How the row's other links show, `.none` where a pointer finds them.
    package var restingMark: LinkMark

    package init(found: [Range<Int>] = [], engaged: [Range<Int>] = [], engagedMark: LinkMark = .engaged,
                 restingMark: LinkMark = .resting) {
        self.found = found
        self.engaged = engaged
        self.engagedMark = engagedMark
        self.restingMark = restingMark
    }
}

/// Builds the quads each row draws and remembers the rows it built, so a row that hasn't changed draws again
/// from the buffer a renderer kept for its id. It numbers each glyph key the first time a row draws it, and keeps
/// the color table's inputs, so a frame carries only what changed.
package struct RowBuilder {
    /// What a row's quads depend on besides the metrics, which start everything over.
    private struct Key: Hashable {
        let generation: UInt64
        let columns: Int
        let selection: Range<Int>?
        let links: RowLinks
        let matches: [Range<Int>]
        let currentMatch: Range<Int>?

        // Rows that differ only in what draws over them are rare, so the hash leaves that out and equality tells
        // them apart.
        func hash(into hasher: inout Hasher) {
            hasher.combine(generation)
            hasher.combine(columns)
        }
    }

    private struct Built {
        let id: UInt32
        let drawsAnything: Bool
        let blinks: Bool
        let keepsContrast: Bool
        /// Whether its placeholders show any image, which `rowImages` lists.
        let showsImages: Bool
    }

    private var built: [Key: Built] = [:]
    /// The image each image quad of the latest frame's rows shows, with its row's id. Kept apart from `built`, so a
    /// frame without images copies nothing it must count.
    private var rowImages: [(row: UInt32, image: UInt32)] = []
    /// Ids wrap after 2³² rows, long after a renderer dropped the buffer of the row that last had one.
    private var nextRow: UInt32 = 0
    private var keys: [GlyphKey] = []
    /// The numbers of clusters' glyphs. A cluster holds more than one scalar, so its key never matches a glyph
    /// in `scalarNumbers`.
    private var numbers: [GlyphKey: UInt32] = [:]
    /// The numbers of glyphs that are one scalar, keyed as `glyph` packs them, so most cells find their glyph
    /// without building its text.
    private var scalarNumbers: [UInt64: UInt32] = [:]
    /// The theme the color table was made from, nil until a frame carries it, and the program's colors.
    private var theme: TerminalTheme?
    private var program = Terminal.ProgramColors()
    /// The color each token names, which decides the inks of text that keeps its contrast.
    private var table: [Terminal.RGB] = []
    /// Which colors are the theme's, as `Paint.themeColors` packs them.
    private var themeColors = Paint.themeColors(under: .init())
    /// The paper the theme's own colors read on, its background, or no token when the program set the background.
    private var themePaper = Paint.background
    /// The latest colors text took, and the ink that keeps its contrast there, nil where both are the program's.
    private var latestLegible: (ink: UInt32, paper: UInt32, legible: UInt32?) = (.max, .max, nil)
    private var metrics: GridMetrics?
    /// The images the latest frame listed, so a frame carries only the PNGs a renderer doesn't have at their size.
    private var listed: [Viewport.Frame.Image] = []
    private var cursorBlink = CursorBlink()
    /// A copy's selection lights up in its text's color and settles back, which a copy starts.
    package var copyGlow = Viewport.Animation(duration: 0.45)
    /// Find's current match grows a little and settles, as Safari's does, which find starts when it shows a match.
    package var findPop = Viewport.Animation(duration: 0.22)
    /// The command bar under the pointer fades in, and out once the pointer leaves it, which ``fadeHover(in:)``
    /// starts. Each fade starts from how far the bar showed, `hoverFrom`, so a pointer that crosses the padding
    /// doesn't flash it, and `hoverShown` is how far it showed in the latest frame, from 0 to 1.
    private var hoverFade = Viewport.Animation(duration: 0.1)
    private var hoverShown = 0.0, hoverFrom = 0.0
    /// The bar of the command a jump lands on holds until a second after the first frame that shows it, which draws
    /// no frames, then fades over ``landingFade``. ``land()`` starts it.
    private var landing = Landing.over
    private var landingFade = Viewport.Animation(duration: 0.25)
    private enum Landing: Equatable { case over, starting, held(until: Double), fading }
    /// Text a delete key erased, which fades out over its cells while they stay blank, each on its own clock, as
    /// ``fade(_:of:line:alternate:)`` starts it: its columns, the row before the delete, and the line, counted from
    /// the first that history held, on the main or alternate screen. It empties once none plays.
    private var erased: [(columns: Range<Int>, row: Terminal.Row, line: Int, alternate: Bool,
                          fade: Viewport.Animation)] = []
    /// Whether the latest frame's blinking text fades.
    private var fades = false

    package init() {}

    /// The key a frame's glyph number names.
    package func key(_ number: UInt32) -> GlyphKey {
        keys[Int(number)]
    }

    /// Starts over, as when a renderer's atlas does: the next frame builds every row, numbers glyphs from 0,
    /// carries the color table and starts its blinks over. A renderer that draws another terminal calls it too,
    /// because row generations count within one terminal, so another's rows could match ones built here, and its
    /// cursor could sit where a hidden one blinked. The animations play on, so a pop that starts before the first
    /// frame or across a resize still shows. Another terminal has no selection or current match of its own yet,
    /// which stops them, and none of the text this one erased.
    package mutating func reset() {
        cursorBlink.stop()
        fades = false
        erased.removeAll()
        built.removeAll()
        rowImages.removeAll()
        keys.removeAll()
        numbers.removeAll()
        scalarNumbers.removeAll()
        theme = nil
        listed.removeAll()
    }

    /// The frame of `rows` of `terminal` on a canvas `width` × `height` pixels, with every row, the cursor in row
    /// `cursorRow` of them, the selection, find's matches and links `part` pixels above its place. The rows of
    /// `selection`, `matches` and `currentMatch` count from `firstRow`, the first of `rows`. `links` holds each row's
    /// found addresses and engaged
    /// link, which its cells' styles don't carry. `matches` are in order and include `currentMatch`. Each cell takes
    /// the first colors that cover it of the cursor, the selection, the current match, a match and its own. Unless
    /// `focused`, a block cursor outlines its cell and leaves the glyph's colors.
    ///
    /// A failed command's prompt row draws its part of the command bar in the theme's red. Over the rows, the whole
    /// bar beside the `hovered` command's absolute rows shows faintly, fading out once the pointer has `left` it, and
    /// the `landed` command's shows in `accent`, or the theme's blue without one, which names its command by its
    /// prompt's absolute row, like the selection.
    ///
    /// The frame shows at `time`, in seconds on the clock the view draws by, which sets blinking text's opacity and
    /// how far a copy's glow, find's pop, erased text's fade and the command bars' fades have played. When the view
    /// `reducesMotion`, blinking text holds still and the pop doesn't play. With `cursorBlinks`, a focused cursor
    /// blinks unless the program chose a steady one. The cursor takes `cursorShape` until the program chooses its own.
    ///
    /// Out of line, so the viewport's frame, which only gathers what this takes, folds into the view that asks for it,
    /// and the browser's page loads about 0.4 KB less.
    @inline(never)
    package mutating func frame(_ rows: [Terminal.Row], of terminal: Terminal, cursorRow: Int,
                                width: Int, height: Int, metrics: GridMetrics,
                                theme: TerminalTheme, part: Int = 0, firstRow: Int = 0, selection: Selection? = nil,
                                links: [RowLinks] = [], matches: [Selection] = [], currentMatch: Selection? = nil,
                                hovered: (rows: ClosedRange<Int>, left: Bool)? = nil, landed: Int? = nil,
                                accent: Terminal.RGB? = nil, showsCursor: Bool = true, focused: Bool = true,
                                at time: Double = 0, cursorBlinks: Bool = false,
                                cursorShape: Terminal.CursorShape = .block,
                                reducesMotion: Bool = false) -> Viewport.Frame {
        if self.metrics != metrics {
            reset()
            self.metrics = metrics
        }
        let firstGlyph = UInt32(keys.count)
        var frame = Viewport.Frame(glyphs: firstGlyph..<firstGlyph, clip: metrics.clip(height: height))
        // Rows keep color tokens, so a theme or program color change sends this table. Text that keeps its contrast
        // takes its ink from the table's colors, so its rows build again when they change, and every row does when
        // the program sets or restores a color that decides which colors are the theme's.
        let program = terminal.programColors
        if self.theme != theme || self.program != program {
            let table = Paint.table(theme, program), themeColors = Paint.themeColors(under: program)
            let cells = Int(Paint.cursor)
            if themeColors != self.themeColors {
                built.removeAll()
            } else if !table[..<cells].elementsEqual(self.table.prefix(cells)) {
                built = built.filter { !$0.value.keepsContrast }
            }
            frame.colors = table
            (self.theme, self.program, self.table, self.themeColors) = (theme, program, table, themeColors)
            themePaper = Paint.isTheme(Paint.background, themeColors) ? Paint.background : .max
            latestLegible = (.max, .max, nil)
        }
        let columns = terminal.size.columns
        let count = min(columns, metrics.size(width: width, height: height).columns)
        let drawn = metrics.rows(part: part, height: height).clamped(to: rows.indices)
        var next = [Key: Built](minimumCapacity: drawn.count)
        // Matches don't overlap, so only the one before the first that starts in the drawn rows can reach into them.
        let firstDrawn = Viewport.Cell(row: firstRow + drawn.lowerBound, column: 0)
        var firstMatch = max(0, matches.count(startingBefore: firstDrawn) - 1)
        var images: [UInt32] = [], nextRowImages: [(row: UInt32, image: UInt32)] = []
        for y in drawn {
            let row = rows[y], line = firstRow + y
            let range = selection?.columns(in: line, width: count)
            let marks = links.indices.contains(y) ? links[y] : RowLinks()
            while firstMatch < matches.count, matches[firstMatch].headRow < line { firstMatch += 1 }
            var found: [Range<Int>] = []
            for match in matches[firstMatch...] {
                guard match.anchorRow <= line else { break }
                if let columns = match.columns(in: line, width: count) { found.append(columns) }
            }
            let current = currentMatch?.columns(in: line, width: count)
            let key = Key(generation: row.generation, columns: count, selection: range, links: marks, matches: found,
                          currentMatch: current)
            let top = metrics.y(y) - Float(part)
            if let row = next[key] ?? built[key] {
                next[key] = row
                if row.drawsAnything { frame.rows.append(Viewport.Frame.Row(id: row.id, top: top, quads: nil)) }
                frame.blinks = frame.blinks || row.blinks
                if row.showsImages {
                    for shown in rowImages where shown.row == row.id {
                        nextRowImages.append(shown)
                        if !images.contains(shown.image) { images.append(shown.image) }
                    }
                }
                continue
            }
            var quads = Quads(metrics: metrics)
            quads.list.reserveCapacity(count)
            // Past its stored cells a row is blank in the default style, which draws nothing unless selected or
            // matched.
            let end = range == nil && found.isEmpty ? min(count, row.length) : count
            var nextFound = 0
            // The paper of the match that covers `column`, if any. Columns only grow along the row, and matches are
            // in order, so the first that hasn't ended is the only one that can cover it.
            func match(at column: Int) -> UInt32? {
                guard !found.isEmpty else { return nil }
                while nextFound < found.count, found[nextFound].upperBound <= column { nextFound += 1 }
                guard nextFound < found.count, found[nextFound].contains(column) else { return nil }
                return found[nextFound] == current ? Paint.currentMatch : Paint.match
            }
            var column = 0
            while column < end {
                let cell = row.stored(at: column)
                let span = column..<(column + max(1, cell.width))
                let spills = spills(cell, of: row, into: span.upperBound, count: count)
                let highlight = range?.overlaps(span) == true ? Paint.selection : match(at: column)
                // A glyph that draws across the blank cell after it goes after that cell, over its background.
                if spills {
                    let blank = row.stored(at: span.upperBound)
                    add(blank, of: row, column: span.upperBound, available: count - span.upperBound,
                        highlight: range?.contains(span.upperBound) == true ? Paint.selection : match(at: span.upperBound),
                        links: marks, to: &quads)
                }
                add(cell, of: row, column: column, available: count - column, spills: spills, highlight: highlight,
                    links: marks, to: &quads)
                column = span.upperBound + (spills ? 1 : 0)
            }
            if case .prompt(failed: true)? = row.mark { quads.failedCommand() }
            // A row's images come together after its other quads, which never reach into a placeholder's cell, so a
            // renderer draws them in one span over their cells' backgrounds.
            let id = nextRow
            nextRow &+= 1
            if !quads.images.isEmpty {
                quads.list += quads.images
                for quad in quads.images {
                    nextRowImages.append((id, quad.glyph))
                    if !images.contains(quad.glyph) { images.append(quad.glyph) }
                }
            }
            next[key] = Built(id: id, drawsAnything: !quads.list.isEmpty, blinks: quads.blinks,
                              keepsContrast: quads.keepsContrast, showsImages: !quads.images.isEmpty)
            if !quads.list.isEmpty { frame.rows.append(Viewport.Frame.Row(id: id, top: top, quads: quads.list)) }
            frame.blinks = frame.blinks || quads.blinks
            frame.rowsBuilt += 1
        }
        built = next
        rowImages = nextRowImages
        if !images.isEmpty || !listed.isEmpty { frame.images = list(images, of: terminal, metrics: metrics) }
        // A pending wrap puts the logical cursor just beyond the right margin.
        var x = min(terminal.cursorColumn, columns - 1)
        let drawsCursor = showsCursor && terminal.modes.cursorVisible && drawn.contains(cursorRow)
            && x >= 0 && x < count
        let blinking = drawsCursor && cursorBlinks && focused && terminal.modes.cursorBlinkOverride != false
        let shape = terminal.modes.cursorShape ?? cursorShape
        // The cursor has its own quads, so its blink builds no row.
        let hidden = cursorBlink.hides(blinking ? SIMD2(terminal.cursorColumn, cursorRow) : nil, at: time)
        if drawsCursor, !hidden {
            let row = rows[cursorRow]
            if x > 0, row[x].width == 0, row[x - 1].width == 2 { x -= 1 }
            var quads = Quads(metrics: metrics)
            let span = x..<(x + max(1, row[x].width))
            let left = metrics.x(x)
            let right = metrics.x(min(count, span.upperBound))
            let thickness = max(1, Float((2 * metrics.scale).rounded()))
            let height = Float(metrics.rowHeightPixels)
            let selected = selection?.columns(in: firstRow + cursorRow, width: count)?.overlaps(span) == true
            let paint = selected ? Paint.selectionForeground : Paint.cursor
            switch shape {
            case .block where !focused:
                let edge = max(1, Float(metrics.scale.rounded()))
                quads.fill(x: left, y: 0, width: right - left, height: edge, paint: paint)
                quads.fill(x: left, y: height - edge, width: right - left, height: edge, paint: paint)
                quads.fill(x: left, y: edge, width: edge, height: height - 2 * edge, paint: paint)
                quads.fill(x: right - edge, y: edge, width: edge, height: height - 2 * edge, paint: paint)
            case .block:
                let marks = links.indices.contains(cursorRow) ? links[cursorRow] : RowLinks()
                let cell = row.stored(at: x)
                add(cell, of: row, column: x, available: count - x,
                    spills: spills(cell, of: row, into: span.upperBound, count: count), underCursor: true,
                    highlight: selected ? Paint.selection : nil, links: marks, to: &quads)
            case .bar:
                quads.fill(x: left, y: 0, width: min(thickness, right - left), height: height, paint: paint)
            case .underline:
                quads.fill(x: left, y: height - thickness, width: right - left, height: thickness, paint: paint)
            }
            frame.cursor = (top: metrics.y(cursorRow) - Float(part), quads: quads.list)
        }
        // `quads` over the rows at `opacity`, moved down by `top`. Out of line, so the animations share one copy.
        @inline(never) func overlay(_ quads: [Quad], top: Float = 0, opacity: Float = 1) {
            frame.overlays.append(Viewport.Frame.Overlay(top: top, quads: quads, clip: frame.clip, opacity: opacity))
        }
        // The selection's rows in its text's color at `opacity`, over the selection's paper.
        func glow(_ selection: Selection, opacity: Float) {
            var quads = Quads(metrics: metrics)
            for y in drawn {
                guard let columns = selection.columns(in: firstRow + y, width: count) else { continue }
                let left = metrics.x(columns.lowerBound)
                quads.fill(x: left, y: metrics.y(y) - Float(part), width: metrics.x(columns.upperBound) - left,
                           height: Float(metrics.rowHeightPixels), paint: Paint.selectionForeground)
            }
            guard !quads.list.isEmpty else { return }
            overlay(quads.list, opacity: opacity)
        }
        // Each row of the match's cells again, as the row draws them, grown by `scale` about their middle. A row at
        // the top or bottom grows into the padding.
        func pop(_ match: Selection, scale: Float) {
            guard !frame.clip.isEmpty else { return }
            let growth = Int((Float(metrics.rowHeightPixels) * (scale - 1) / 2).rounded(.up))
            let clip = max(0, frame.clip.lowerBound - growth)..<min(height, frame.clip.upperBound + growth)
            for y in drawn {
                guard let columns = match.columns(in: firstRow + y, width: count) else { continue }
                let row = rows[y]
                let marks = links.indices.contains(y) ? links[y] : RowLinks()
                var quads = Quads(metrics: metrics)
                var column = columns.lowerBound
                while column < columns.upperBound {
                    let cell = row.stored(at: column)
                    let next = column + max(1, cell.width)
                    let spills = spills(cell, of: row, into: next, count: count)
                    if spills, next < columns.upperBound {
                        add(row.stored(at: next), of: row, column: next, available: count - next,
                            highlight: Paint.currentMatch, links: marks, to: &quads)
                    }
                    add(cell, of: row, column: column, available: count - column, spills: spills,
                        highlight: Paint.currentMatch, links: marks, to: &quads)
                    column = next + (spills ? 1 : 0)
                }
                let top = metrics.y(y) - Float(part)
                let middle = SIMD2((metrics.x(columns.lowerBound) + metrics.x(columns.upperBound)) / 2,
                                   top + Float(metrics.rowHeightPixels) / 2)
                frame.overlays.append(Viewport.Frame.Overlay(top: top, quads: quads.list, clip: clip, scale: scale,
                                                             center: middle))
            }
        }
        // Each erased text's cells as its row drew them before the delete, over those still blank, fading out. Its fade
        // ends there, and its cells that took new text show only that. A focused block cursor would hide the cell it
        // sits on, so while that cell fades the cursor draws first as an overlay, and the text's overlay draws over it
        // with that cell's glyph in the cursor's text color, as a block cursor shows the glyph under it.
        func fadeErased() {
            let block = focused && shape == .block
            var playing = false
            for index in erased.indices {
                guard let t = erased[index].fade.progress(at: time) else { continue }
                playing = true
                let (columns, row, line, alternate, _) = erased[index]
                let y = line &- terminal.history.evictedRows &- firstRow
                guard alternate == terminal.isAlternate, drawn.contains(y) else { continue }
                var quads = Quads(metrics: metrics), covers = false
                for column in columns where column < count {
                    let cell = row.stored(at: column), now = rows[y].stored(at: column).scalar
                    guard cell.width > 0, now == 0 || now == 0x20 else { continue }
                    let underCursor = block && frame.cursor != nil && y == cursorRow && column == x
                    covers = covers || underCursor
                    add(cell, of: row, column: column, available: count - column, underCursor: underCursor,
                        highlight: nil, links: RowLinks(), to: &quads)
                }
                if covers, let cursor = frame.cursor {
                    overlay(cursor.quads, top: cursor.top)
                    frame.cursor = nil
                }
                if !quads.list.isEmpty { overlay(quads.list, top: metrics.y(y) - Float(part), opacity: Float(1 - t)) }
            }
            if !playing { erased.removeAll() }
        }
        // The command bar beside `lines` in `paint` at `opacity`. A failed command's bar hangs from the middle of its
        // dot, which draws over it at `red`, so the dot stays red. An end past the clip stops a row beyond it, so the
        // clip cuts it square, and a round end always means the command ends there. Out of line, so the hovered and
        // landed bars share one copy.
        @inline(never) func commandBar(_ lines: ClosedRange<Int>, paint: UInt32, opacity: Float, red: Float) {
            guard let bar = metrics.commandBar, opacity > 0 else { return }
            let rowHeight = Float(metrics.rowHeightPixels), prompt = lines.lowerBound - firstRow
            var failed = false
            if drawn.contains(prompt), case .prompt(failed: true)? = rows[prompt].mark { failed = true }
            let start = failed ? bar.dot.y + (bar.dot.size / 2).rounded(.down) : bar.inset
            let top = max(metrics.y(prompt) - Float(part) + start, Float(frame.clip.lowerBound) - rowHeight)
            let bottom = min(metrics.y(lines.upperBound + 1 - firstRow) - Float(part) - bar.inset,
                             Float(frame.clip.upperBound) + rowHeight)
            guard top < bottom else { return }
            let whole = Quad(x: bar.x, y: top, width: bar.width, height: bottom - top, paint: paint,
                             material: Material.capsule)
            overlay([whole], opacity: opacity)
            guard failed else { return }
            var dot = Quads(metrics: metrics)
            dot.failedCommand()
            overlay(dot.list, top: metrics.y(prompt) - Float(part), opacity: red)
        }
        // The animations playing at `time`, out of line so this function stays small enough for the row loop's
        // lookups to inline, which keeps every frame as fast as one with no animation.
        @inline(never) func animate() {
            // An animation with nothing to show stops, so the view doesn't draw for it.
            if selection == nil { copyGlow.stop() }
            if currentMatch == nil || reducesMotion { findPop.stop() }
            if let hovered {
                let shows = hovered.left ? 0.0 : 1
                hoverShown = hoverFade.progress(at: time).map { hoverFrom + (shows - hoverFrom) * $0 } ?? shows
                // The label color at 22%, black or white against the canvas, as an unfocused split's handle shows.
                let ink = table[Int(Paint.background)].ink
                commandBar(hovered.rows, paint: Paint.token(.rgb(ink.red, ink.green, ink.blue), default: 0),
                           opacity: Float(0.22 * hoverShown), red: Float(hoverShown))
            } else {
                hoverFade.stop()
                hoverShown = 0
            }
            if let landed = landed.flatMap(terminal.commandRows) {
                if landing == .starting { landing = .held(until: time + 1) }
                if case .held(let until) = landing, time >= until {
                    landing = .fading
                    landingFade.start()
                }
                var fade = 1.0
                if landing == .fading {
                    if let t = landingFade.progress(at: time) { fade = 1 - t } else { landing = .over }
                }
                if landing != .over {
                    let blue = accent ?? theme.palette.ansi[4]
                    commandBar(landed, paint: Paint.token(.rgb(blue.red, blue.green, blue.blue), default: 0),
                               opacity: Float(fade), red: Float(fade))
                }
            } else {
                landing = .over
            }
            if let t = copyGlow.progress(at: time), let selection {
                glow(selection, opacity: Float(0.45 * (1 - t) * (1 - t)))
            }
            // The pop begins at the match's own size, so its first frame draws the rows alone. It grows quickly to
            // 18% a third of the way in, then eases back and comes to rest with no speed left, like Safari's.
            if let t = findPop.progress(at: time), t > 0, let currentMatch {
                pop(currentMatch, scale: Float(1 + 1.215 * t * (1 - t) * (1 - t)))
            }
            // Erased text only fades, which moves nothing, so it plays when the view reduces motion too.
            if !erased.isEmpty { fadeErased() }
            frame.moves = findPop.isPlaying
        }
        animate()
        frame.glyphs = firstGlyph..<UInt32(keys.count)
        fades = frame.blinks && !reducesMotion
        if fades { frame.blinkOpacity = TextBlink.opacity(at: time) }
        frame.nextFrame = nextFrame(after: time)
        return frame
    }

    /// The images with `ids` that `terminal` holds, each fitted to its box, with the PNGs the latest frame didn't
    /// list at the same version and size. Out of line, so a frame without images retires no more instructions.
    @inline(never)
    private mutating func list(_ ids: [UInt32], of terminal: Terminal, metrics: GridMetrics) -> [Viewport.Frame.Image] {
        var images: [Viewport.Frame.Image] = []
        for id in ids {
            guard let image = terminal.image(id) else { continue }
            let box = (width: Int((Double(image.columns) * metrics.advancePixels).rounded()),
                       height: image.rows * metrics.rowHeightPixels)
            let scale = min(Double(box.width) / Double(image.width), Double(box.height) / Double(image.height))
            let width = min(box.width, max(1, Int((Double(image.width) * scale).rounded())))
            let height = min(box.height, max(1, Int((Double(image.height) * scale).rounded())))
            let known = listed.contains {
                $0.id == id && $0.version == image.version && $0.width == width && $0.height == height
            }
            images.append(Viewport.Frame.Image(id: id, version: image.version, x: (box.width - width) / 2,
                                               y: (box.height - height) / 2, width: width, height: height,
                                               png: known ? nil : image.png))
        }
        listed = images
        return images
    }

    /// When the picture next changes on its own after `time`: at once while an animation plays or during a fade of
    /// the latest frame's blinking text, otherwise at its next fade or the cursor's next switch. It's nil when
    /// nothing plays or blinks.
    package func nextFrame(after time: Double) -> Double? {
        if copyGlow.isPlaying || findPop.isPlaying || hoverFade.isPlaying || !erased.isEmpty { return time }
        var next = fades ? TextBlink.nextFade(from: time) : nil
        if let cursor = cursorBlink.next(after: time) { next = min(next ?? cursor, cursor) }
        switch landing {
        case .over: return next
        case .starting, .fading: return time
        case .held(let until): return min(next ?? until, until)
        }
    }

    /// Fades the hovered command's bar in from the next frame, or out unless `in`, from as far as it shows.
    package mutating func fadeHover(in: Bool) {
        hoverFrom = hoverShown
        hoverFade = Viewport.Animation(duration: `in` ? 0.1 : 0.15)
        hoverFade.start()
    }

    /// Whether the hovered command's bar shows or is fading.
    package var isHovering: Bool { hoverShown > 0 || hoverFade.isPlaying }

    /// Shows the landed command's bar from the next frame, from the start of its hold again if it shows already.
    package mutating func land() {
        landing = .starting
        landingFade.stop()
    }

    /// Fades out `columns` of `row`, text a delete key erased, over 0.12 s from the next frame. `line` counts from the
    /// first line history held, on the main screen or the `alternate` one. It takes over from the fade of any text it
    /// erased again.
    package mutating func fade(_ columns: Range<Int>, of row: Terminal.Row, line: Int, alternate: Bool) {
        for index in erased.indices where erased[index].line == line && erased[index].alternate == alternate
            && erased[index].columns.overlaps(columns) {
            erased[index].fade.stop()
        }
        var fade = Viewport.Animation(duration: 0.12)
        fade.start()
        erased.append((columns, row, line, alternate, fade))
    }

    /// Whether the landed command's bar shows or is about to.
    package var isLanding: Bool { landing != .over }

    /// Shows a blinking cursor and starts its cycle again at `time`, as a keystroke does. It returns whether the
    /// cursor was hidden, so the view draws again at once.
    package mutating func restartCursorBlink(at time: Double) -> Bool { cursorBlink.restart(at: time) }

    /// Stops both blinks until the next frame, which starts the cursor shown, as when a hidden view shows again,
    /// and stops the animations.
    package mutating func stopBlinking() {
        cursorBlink.stop()
        copyGlow.stop()
        findPop.stop()
        hoverFade.stop()
        hoverShown = 0
        landing = .over
        fades = false
        erased.removeAll()
    }

    /// Whether the glyph in a cell may draw across the cell at `next`, which is blank and on the same row. Box
    /// drawing fills its own cells, and ASCII, with any accents a cluster adds, fits a monospaced font's, so only
    /// other text spills.
    private func spills(_ cell: Terminal.StoredCell, of row: Terminal.Row, into next: Int, count: Int) -> Bool {
        guard cell.scalar > 0x7f, next < count, !BoxDrawing.draws(cell.scalar) else { return false }
        let after = row.stored(at: next).scalar
        return (after == 0 || after == 0x20) && (row.clusters.isEmpty || row.clusters[next] == nil)
    }

    /// A cell's quads: its background, its glyph, then the lines drawn with its text. When the glyph `spills`, its
    /// quad crosses the next cell too, except under the cursor, which keeps its copy in the cell's own columns. A
    /// `highlight` is the paper of the selection or the match that covers the cell, whose text takes the paint after
    /// it. Kept out of line, a frame retires fewer instructions and the browser view's module is smaller.
    @inline(never)
    private mutating func add(_ cell: Terminal.StoredCell, of row: Terminal.Row, column: Int, available: Int,
                              spills: Bool = false, underCursor: Bool = false, highlight: UInt32?, links: RowLinks,
                              to quads: inout Quads) {
        let metrics = quads.metrics
        let x = metrics.x(column)
        let columns = min(max(1, cell.width), available)
        let width = metrics.x(column + columns) - x
        let height = Float(metrics.rowHeightPixels)
        let style = row.style(of: cell, at: column)
        let link = links.engaged.contains { $0.contains(column) } ? links.engagedMark
            : style.link != 0 || links.found.contains { $0.contains(column) } ? links.restingMark : .none
        var ink = Paint.token(style.foreground, default: Paint.foreground)
        var paper = Paint.token(style.background, default: Paint.background)
        if style.inverse { swap(&ink, &paper) }
        // The theme chose its colors to read on its own background, so only text on another keeps its contrast.
        if paper != themePaper, highlight == nil, !underCursor {
            ink = legible(ink, on: paper, cell.scalar, style: style, to: &quads)
        }
        var underline = Paint.token(style.underlineColor, default: ink)
        if let highlight { (ink, paper) = (highlight &+ 1, highlight) }
        if underCursor {
            let selected = highlight == Paint.selection
            ink = selected ? Paint.selection : Paint.cursorForeground
            paper = selected ? Paint.selectionForeground : Paint.cursor
        }
        let engaged = link == .engaged || link == .pressed
        if highlight != nil || underCursor || engaged { underline = ink }
        if paper != Paint.background {
            quads.fill(x: x, y: 0, width: width, height: height, paint: paper)
        }
        if link == .pressed { quads.fill(x: x, y: 0, width: width, height: height, paint: Paint.foreground, effects: Effect.press) }
        // Concealed text keeps its background, selection and cursor. Copy still includes it.
        guard !style.invisible, link != .lifted else { return }
        // The cell being edited stays legible, so the cursor holds its glyph steady.
        let effects = (style.dim ? Effect.dim : 0) | (style.blink && !underCursor ? Effect.blink : 0)
        if let glyph = glyph(cell, of: row, column: column, width: Int(width), spills: spills, style: style, ink: ink,
                             to: &quads) {
            let reach = spills && !underCursor ? metrics.x(column + columns + 1) - x : width
            // One tile pixel per device pixel, even when cumulative snapping leaves this cell a pixel narrower
            // than its tile.
            quads.append(Quad(x: x, y: 0, width: min(reach, Float(keys[Int(glyph)].width(in: metrics))), height: height,
                              paint: ink, material: Material.glyph, effects: effects, glyph: glyph))
        } else if cell.scalar == Placeholder.scalar {
            // The image takes the placeholder's cell, so its lines draw nothing.
            return
        }
        let line = metrics.decorations
        switch engaged ? .single : style.underline {
        case .none:
            if link == .resting { quads.dashes(column..<(column + columns), paint: underline, effects: effects | Effect.linkMark) }
        case .single:
            quads.fill(x: x, y: line.underline, width: width, height: line.thickness, paint: underline, effects: effects)
        case .double:
            quads.fill(x: x, y: line.underline, width: width, height: line.doubleThickness, paint: underline, effects: effects)
            quads.fill(x: x, y: line.underline + line.band - line.doubleThickness, width: width, height: line.doubleThickness,
                       paint: underline, effects: effects)
        case .curly:
            quads.append(Quad(x: x, y: line.underline, width: width, height: line.band, paint: underline,
                              material: Material.curl, effects: effects))
        case .dotted:
            quads.append(Quad(x: x, y: line.underline, width: width, height: line.thickness, paint: underline,
                              material: Material.dots, effects: effects))
        case .dashed:
            quads.dashes(column..<(column + columns), paint: underline, effects: effects)
        }
        if style.strikethrough {
            quads.fill(x: x, y: line.strikethrough, width: width, height: line.thickness, paint: ink, effects: effects)
        }
        if style.overline { quads.fill(x: x, y: line.overline, width: width, height: line.thickness, paint: ink, effects: effects) }
    }

    /// The ink a cell's text takes on `paper`. Where the theme chose either color, text keeps its contrast, as
    /// `Paint.legible` gives it, and the row builds again when the table changes. A shape, such as a powerline
    /// separator, keeps its color, which joins it to the paper beside it, and so does a blank cell with no line or
    /// link, which shows no ink. Out of line, so a cell on the theme's background retires no more instructions.
    @inline(never)
    private mutating func legible(_ ink: UInt32, on paper: UInt32, _ scalar: UInt32, style: Terminal.Style,
                                  to quads: inout Quads) -> UInt32 {
        // The cells of a run share their colors, so the latest answer usually serves the next.
        if latestLegible.ink != ink || latestLegible.paper != paper {
            let theme = Paint.isTheme(ink, themeColors) || Paint.isTheme(paper, themeColors)
            latestLegible = (ink, paper, theme ? Paint.legible(ink, on: paper, in: table) : nil)
        }
        guard let legible = latestLegible.legible, !BoxDrawing.draws(scalar),
              scalar > 0x20 || style.underline != .none || style.strikethrough
                || style.overline || style.link != 0 else { return ink }
        quads.keepsContrast = true
        return legible
    }

    /// The number of the glyph a cell `width` pixels wide shows, or nil when it shows none. An image's placeholder
    /// shows its part of the image in `quads` instead, which a selection, whose text takes its own `ink`, dims. Only
    /// clusters and text that misses the cache reach a placeholder's test, and placeholders never join the cache, so
    /// other text pays nothing for images.
    private mutating func glyph(_ cell: Terminal.StoredCell, of row: Terminal.Row, column: Int, width: Int,
                                spills: Bool, style: Terminal.Style, ink: UInt32, to quads: inout Quads) -> UInt32? {
        let scalar = cell.scalar, columns = max(1, cell.width), room = columns + (spills ? 1 : 0)
        guard scalar != 0 else { return nil }
        if !row.clusters.isEmpty, let text = row.clusters[column] {
            guard scalar != Placeholder.scalar else {
                quads.show(row, column: column, effects: ink == Paint.selectionForeground ? Effect.dim : 0)
                return nil
            }
            return number(.text(text, columns: columns, room: room, bold: style.bold, italic: style.italic))
        }
        guard scalar != 0x20 else { return nil }
        // The scalar takes the low 21 bits. Text adds its columns, bold, italic and whether it spills above them,
        // and a box character its width in pixels from bit 32.
        let box = BoxDrawing.draws(scalar)
        let key = UInt64(scalar) | (box ? UInt64(width) << 32
            : UInt64(columns) << 21 | (style.bold ? 1 << 23 : 0) | (style.italic ? 1 << 24 : 0) | (spills ? 1 << 25 : 0))
        if let number = scalarNumbers[key] { return number }
        guard scalar != Placeholder.scalar else {
            quads.show(row, column: column, effects: ink == Paint.selectionForeground ? Effect.dim : 0)
            return nil
        }
        let character = Unicode.Scalar(scalar)!
        let number = UInt32(keys.count)
        keys.append(box ? .box(character, width: width)
            : .text(String(character), columns: columns, room: room, bold: style.bold, italic: style.italic))
        scalarNumbers[key] = number
        return number
    }

    private mutating func number(_ key: GlyphKey) -> UInt32 {
        if let number = numbers[key] { return number }
        let number = UInt32(keys.count)
        keys.append(key)
        numbers[key] = number
        return number
    }

    /// One row's quads as they're built, whether any of their ink blinks, and whether any text keeps its contrast,
    /// so its ink depends on the color table.
    private struct Quads {
        let metrics: GridMetrics
        var list: [Quad] = []
        var blinks = false
        var keepsContrast = false
        /// The quads of the images the row's placeholders show, which go after its other quads, and the latest
        /// placeholder with its column, from which the next may take what its marks leave out.
        var images: [Quad] = []
        private var latest: (column: Int, placeholder: Placeholder)?

        /// The placeholder in the cell just before `column`, if it holds one.
        private func placeholder(before column: Int) -> Placeholder? {
            latest?.column == column - 1 ? latest?.placeholder : nil
        }

        /// The part of its image that the placeholder in `column` of `row` shows. It joins the quad of the cell before
        /// when that shows the same image's row, its column just before and the same `effects`. Out of line, so the
        /// two paths that reach it stay small.
        @inline(never)
        mutating func show(_ row: Terminal.Row, column: Int, effects: UInt32) {
            let left = placeholder(before: column)
            let style = row.style(of: row.stored(at: column), at: column)
            let placeholder = Placeholder(row.clusters[column], style: style, after: left)
            latest = (column, placeholder)
            guard placeholder.image != 0 else { return }
            let x = metrics.x(column), right = metrics.x(column + 1)
            if let left, let last = images.last, left.image == placeholder.image, left.row == placeholder.row,
               left.column + 1 == placeholder.column, last.effects == effects, last.x + last.width == x {
                images[images.count - 1].width = right - last.x
                return
            }
            let across = Int(x - metrics.x(column - placeholder.column))
            let down = placeholder.row * metrics.rowHeightPixels
            images.append(Quad(x: x, y: 0, width: right - x, height: Float(metrics.rowHeightPixels),
                               paint: UInt32(min(down, 0xffff)) << 16 | UInt32(min(across, 0xffff)),
                               material: Material.image, effects: effects, glyph: placeholder.image))
        }

        mutating func append(_ quad: Quad) {
            if quad.effects & Effect.blink != 0 { blinks = true }
            list.append(quad)
        }

        mutating func fill(x: Float, y: Float, width: Float, height: Float, paint: UInt32, effects: UInt32 = 0) {
            append(Quad(x: x, y: y, width: width, height: height, paint: paint, material: Material.solid, effects: effects))
        }

        /// A failed command's dot beside its prompt row, in the theme's red. A square capsule is a circle.
        mutating func failedCommand() {
            guard let dot = metrics.commandBar?.dot else { return }
            append(Quad(x: dot.x, y: dot.y, width: dot.size, height: dot.size, paint: Paint.failed,
                        material: Material.capsule))
        }

        /// An underline whose columns each clear their middle third, so every dash bridges two cells rather than
        /// sitting under one like an underscore, and the dashes keep the grid's rhythm.
        mutating func dashes(_ columns: Range<Int>, paint: UInt32, effects: UInt32) {
            let line = metrics.decorations
            for column in columns {
                let left = metrics.x(column), right = metrics.x(column + 1)
                let gap = ((right - left) / 3).rounded(), start = left + ((right - left - gap) / 2).rounded()
                fill(x: left, y: line.underline, width: start - left, height: line.thickness, paint: paint, effects: effects)
                fill(x: start + gap, y: line.underline, width: right - (start + gap), height: line.thickness, paint: paint,
                     effects: effects)
            }
        }
    }
}
