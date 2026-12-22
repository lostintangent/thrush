/// What a frame draws over its rows for a moment: the bars of the command under the pointer and of the one a jump lands
/// on, a copy's glow, the pop of find's current match, and the text a delete key erased. Each plays on the clock of the
/// frames that show it and builds no row.
extension Viewport {
    /// The finished command whose bar shows under the pointer, until the bar has faded out.
    package struct HoveredCommand {
        /// Its absolute rows from its prompt's. They stay found while the pointer moves beside them and the frame draws
        /// them, so a long command's bar costs what a short one's does.
        package internal(set) var rows: ClosedRange<Int>
        /// Whether the pointer has left it, so its bar fades out.
        package private(set) var left = false
        fileprivate var fade = Animation(duration: 0.1)
        /// How far the bar shows in the latest frame, from 0 to 1, and how far it showed when its fade began. A fade
        /// goes on from there, so a pointer that crosses the padding doesn't flash it.
        fileprivate var shown = 0.0, from = 0.0

        mutating func fade(in shows: Bool) {
            (left, from) = (!shows, shown)
            fade = Animation(duration: shows ? 0.1 : 0.15)
            fade.start()
        }
    }

    /// The command a jump landed on, by its prompt's absolute row, until its bar has faded out. The bar holds until a
    /// second after the first frame that shows it, which draws no frames, then fades over 0.25 s.
    package struct LandedCommand {
        package internal(set) var prompt: Int
        fileprivate var holdsUntil: Double?

        init(prompt: Int) { self.prompt = prompt }
    }

    /// Text a delete key erased, which fades out over its cells while they stay blank: its absolute row and columns, and
    /// the row's cells before the delete.
    struct ErasedText {
        var row: Int
        let columns: Range<Int>
        let cells: Terminal.Row
        var fade = Animation(duration: 0.12)
    }

    /// Fades the text a delete key's echo erased: the cells the cursor passed leftward on its line, when they held text
    /// before and are blank now and the rest of the line stayed. So a program that shifts the rest over, moves the
    /// cursor without erasing, as Vim's normal mode does, or echoes nothing, as a password prompt does, fades nothing.
    /// It takes over from the fade of any text erased there before. Out of line, so a keystroke's echo with nothing to
    /// fade costs one call.
    @inline(never)
    mutating func fadeErased(in after: borrowing Terminal) {
        guard let before = beforeDelete?.terminal, before.generation != after.generation else { return }
        beforeDelete = nil
        let row = after.history.count + after.cursorRow, was = before.history.count + before.cursorRow
        guard row &+ after.history.evictedRows == was &+ before.history.evictedRows,
              after.cursorColumn < before.cursorColumn else { return }
        let old = before.row(atAbsoluteIndex: was), new = after.row(atAbsoluteIndex: row)
        let columns = after.cursorColumn..<min(before.cursorColumn, after.size.columns)
        // A space a program wrote and a cell nothing has written read the same, so an erase over trailing spaces
        // leaves the rest of the line as it was.
        func text(_ row: Terminal.Row, _ column: Int) -> UInt32 {
            let scalar = row.stored(at: column).scalar
            return scalar == 0x20 ? 0 : scalar
        }
        guard columns.contains(where: { text(old, $0) != 0 }), (columns.lowerBound..<after.size.columns).allSatisfy({
            text(new, $0) == (columns.contains($0) ? 0 : text(old, $0))
        }) else { return }
        for index in erased.indices where erased[index].row == row && erased[index].columns.overlaps(columns) {
            erased[index].fade.stop()
        }
        var text = ErasedText(row: row, columns: columns, cells: old)
        text.fade.start()
        erased.append(text)
    }

    /// History drops its oldest rows, so what draws over them moves up with them, and a bar whose prompt is gone goes.
    mutating func shiftOverlays(by rows: Int) {
        if let command = hoveredCommand?.rows {
            let first = command.lowerBound + rows
            if first >= 0 { hoveredCommand?.rows = first...command.upperBound + rows } else { hoveredCommand = nil }
        }
        landedCommand?.prompt += rows
        if let prompt = landedCommand?.prompt, prompt < 0 { landedCommand = nil }
        for index in erased.indices { erased[index].row += rows }
    }

    /// Stops the blinks and everything that plays over the rows, as when the view hides.
    package mutating func stopAnimating() {
        rows.stopBlinking()
        copyGlow.stop()
        findPop.stop()
        clearOverlays()
    }

    /// Another terminal, screen or grid shows, so nothing drawn over the rows is about them anymore.
    mutating func clearOverlays() { (hoveredCommand, landedCommand, erased, beforeDelete) = (nil, nil, [], nil) }

    /// When the picture next changes on its own after the frame drawn at `time`: at once while an animation plays,
    /// blinking text fades or a drag scrolls the selection, so every refresh draws, otherwise when a landed command's
    /// bar starts to fade or a blink next switches. It's nil when nothing plays or blinks.
    package func nextFrame(after time: Double) -> Double? {
        if scrollsSelection || copyGlow.isPlaying || findPop.isPlaying || hoveredCommand?.fade.isPlaying == true || !erased.isEmpty {
            return time
        }
        let blink = rows.nextFrame(after: time)
        guard let landedCommand else { return blink }
        let fade = max(time, landedCommand.holdsUntil ?? time)
        return min(fade, blink ?? fade)
    }

    /// Draws what plays at `time` over `frame`, whose rows are `shown` from the absolute row `first`, on a canvas
    /// `count` columns wide and `height` pixels high. When the view `reducesMotion` the pop doesn't play, but the
    /// fades do, since they move nothing. Out of line, so a frame with nothing over it costs one call.
    @inline(never)
    mutating func drawOverlays(on frame: inout Frame, _ shown: [Terminal.Row], from first: Int, count: Int,
                               height: Int, links: [RowLinks], theme: TerminalTheme, accent: Terminal.RGB?, blockCursor: Bool,
                               reducesMotion: Bool, at time: Double) {
        guard let box, let metrics else { return }
        let drawn = metrics.rows(part: part, height: height).clamped(to: shown.indices), rowHeight = Float(rowHeight)
        let part = Float(part)
        func y(_ row: Int) -> Float { metrics.y(row - first) - part }
        @inline(never) func overlay(_ quads: [Quad], top: Float = 0, opacity: Float) {
            frame.overlays.append(Frame.Overlay(top: top, quads: quads, clip: frame.clip, opacity: opacity))
        }
        // The command's bar beside `rows`. A failed command's hangs from the middle of its dot, which draws over it at
        // `red`, so the dot stays red. An end past the clip stops a row beyond it, so the clip cuts it square, and a
        // round end always means the command ends there. Out of line, so the two bars share one copy.
        @inline(never) func bar(_ rows: ClosedRange<Int>, color: Terminal.RGB, opacity: Double, red: Double) {
            guard let bar = metrics.commandBar, opacity > 0 else { return }
            let prompt = rows.lowerBound - first
            var failed = false
            if drawn.contains(prompt), case .prompt(failed: true)? = shown[prompt].mark { failed = true }
            let start = failed ? bar.dot.y + (bar.dot.size / 2).rounded(.down) : bar.inset
            let top = max(y(rows.lowerBound) + start, Float(frame.clip.lowerBound) - rowHeight)
            let bottom = min(y(rows.upperBound + 1) - bar.inset, Float(frame.clip.upperBound) + rowHeight)
            guard top < bottom else { return }
            overlay([Quad(x: bar.x, y: top, width: bar.width, height: bottom - top,
                          paint: Paint.token(.rgb(color.red, color.green, color.blue), default: 0),
                          material: Material.capsule)], opacity: Float(opacity))
            guard failed else { return }
            var dot = RowBuilder.Quads(metrics: metrics)
            dot.failedCommand()
            overlay(dot.list, top: y(rows.lowerBound), opacity: Float(red))
        }

        if let command = hoveredCommand {
            let shows = command.left ? 0.0 : 1
            let progress = hoveredCommand!.fade.progress(at: time)
            let level = progress.map { command.from + (shows - command.from) * $0 } ?? shows
            hoveredCommand!.shown = level
            // The label color at 22%, black or white against the canvas, as an unfocused split's handle shows.
            let paper = box.terminal.programColors.resolve(.background, palette: theme.palette, cursor: theme.cursor)
            bar(command.rows, color: paper.ink, opacity: 0.22 * level, red: level)
            if command.left, progress == nil { hoveredCommand = nil }
        }
        if let command = landedCommand {
            let until = command.holdsUntil ?? time + 1
            landedCommand!.holdsUntil = until
            let level = min(1, 1 - (time - until) / 0.25)
            if level > 0, let rows = box.terminal.commandRows(from: command.prompt) {
                bar(rows, color: accent ?? theme.palette.ansi[4], opacity: level, red: level)
            } else {
                landedCommand = nil
            }
        }
        // An animation with nothing to show stops, so the view doesn't draw for it.
        if selection == nil { copyGlow.stop() }
        if let t = copyGlow.progress(at: time), let selection {
            // The selection's rows in its text's color, over the selection's paper.
            var quads = RowBuilder.Quads(metrics: metrics)
            for row in drawn {
                guard let columns = selection.columns(in: first + row, width: count) else { continue }
                let left = metrics.x(columns.lowerBound)
                quads.fill(x: left, y: y(first + row), width: metrics.x(columns.upperBound) - left, height: rowHeight,
                           paint: Paint.selectionForeground)
            }
            if !quads.list.isEmpty { overlay(quads.list, opacity: Float(0.45 * (1 - t) * (1 - t))) }
        }
        // The pop begins at the match's own size, so its first frame draws the rows alone. It grows quickly to 18% a
        // third of the way in, then eases back and comes to rest with no speed left, like Safari's.
        let match = currentMatch.map { matches[$0] }
        if match == nil || reducesMotion { findPop.stop() }
        if let t = findPop.progress(at: time), t > 0, let match, !frame.clip.isEmpty {
            let scale = Float(1 + 1.215 * t * (1 - t) * (1 - t))
            // Each row of the match's cells again, as the row draws them, grown about their middle. A row at the top or
            // bottom grows into the padding.
            let growth = Int((rowHeight * (scale - 1) / 2).rounded(.up))
            let clip = max(0, frame.clip.lowerBound - growth)..<min(height, frame.clip.upperBound + growth)
            for row in drawn {
                guard let columns = match.columns(in: first + row, width: count) else { continue }
                let top = y(first + row)
                let middle = SIMD2((metrics.x(columns.lowerBound) + metrics.x(columns.upperBound)) / 2,
                                   top + rowHeight / 2)
                let quads = rows.quads(of: shown[row], in: columns, count: count, links: links[row],
                                       matches: [columns], currentMatch: columns)
                frame.overlays.append(Frame.Overlay(top: top, quads: quads.list, clip: clip, scale: scale, center: middle))
            }
        }
        frame.moves = findPop.isPlaying || scrollsSelection
        // Each erased text as its row drew it, over each run of its cells that's still blank, so a letter typed into
        // one ends only that cell's part. A focused block cursor would hide the cell it sits on, so while that cell
        // fades the cursor draws first as an overlay, and the text draws over it with that cell's glyph in the cursor's
        // text color, as a block cursor shows the glyph under it.
        let cursor = blockCursor ? self.cursor : nil
        var fades = false
        for index in erased.indices {
            guard let t = erased[index].fade.progress(at: time) else { continue }
            fades = true
            let text = erased[index], columns = text.columns.clamped(to: 0..<count)
            guard drawn.contains(text.row - first) else { continue }
            var start = columns.lowerBound
            for end in columns.lowerBound...columns.upperBound
            where end == columns.upperBound || ![0, 0x20].contains(shown[text.row - first].stored(at: end).scalar) {
                defer { start = end + 1 }
                guard start < end else { continue }
                let run = start..<end
                let covered = cursor.flatMap { $0.row == text.row && run.contains($0.column) ? $0.column : nil }
                if covered != nil, let block = frame.cursor {
                    frame.overlays.append(block)
                    frame.cursor = nil
                }
                overlay(rows.quads(of: text.cells, in: run, count: count, cursor: covered).list, top: y(text.row),
                        opacity: Float(1 - t))
            }
        }
        if !fades { erased = [] }
        frame.glyphs = frame.glyphs.lowerBound..<rows.glyphCount
    }
}
