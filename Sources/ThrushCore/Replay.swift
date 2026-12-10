// Describe a screen in the same VT bytes a program would use to draw it. The client
// starts with a blank terminal of the same size. This path runs only when a reader resumes.
extension Terminal {
    /// A replay names a link without an id `thrush-replay-` and its number, so text that one opening spread
    /// across the screen stays one link on the client. Programs leave these ids to Thrush, since a client can't
    /// tell them from a program's own.
    package static let replayLinkIDPrefix = "thrush-replay-"

    package func replay() -> [UInt8] {
        let promptOptions = (shellRedrawsPrompt ? ";redraw=1" : "") + (shellTakesClicks ? ";click_events=1" : "")
        var writer = ReplayWriter(links: screen.links, openLink: pen.link, promptOptions: promptOptions)
        // A resumed client can keep the title, working directory, progress and colors a program set through a
        // reset, so the replay always sets the title, working directory and progress, and restores the theme's
        // colors before setting this program's. A reset gives the view back its pointer, so a shape needs setting
        // only when the program chose one.
        writer.output += ("\u{1b}]2;" + title + "\u{7}\u{1b}]7;" + workingDirectory + "\u{7}").utf8
        writer.output += ("\u{1b}]9;4;" + String(progress?.state.number ?? 0) + ";" + String(progress?.percent ?? 0)).utf8
        writer.output += "\u{7}".utf8
        if !pointerShape.isEmpty { writer.output += ("\u{1b}]22;" + pointerShape + "\u{7}").utf8 }
        writer.output += "\u{1b}]104\u{7}\u{1b}]110\u{7}\u{1b}]111\u{7}\u{1b}]112\u{7}".utf8
        // A command can run on with its marks gone, so the client starts it, then erases the mark that starting left.
        if commandRunning {
            writer.output += "\u{1b}]133;C\u{7}\u{1b}[2J".utf8
            writer.client.running = true
        }
        if !programColors.isEmpty {
            var settings: [UInt8] = []
            for slot in (0...255).map(ColorSlot.indexed) + [.foreground, .background, .cursor] {
                if let color = programColors[slot] {
                    slot.setting(color, sixteenBit: false, to: &settings)
                    settings.append(0x07)
                }
            }
            writer.output += settings
        }
        // The client starts on the normal screen. Each screen's keyboard flags are pushed while it's active.
        let normal = screen.normal
        writer.push(normal.keyboard)
        if screen.isAlternate {
            writer.output += images.replay(alternate: false)
            writer.draw(normal, command: (commandRunning, promptMarked))
            writer.position(row: normal.row, column: normal.column, in: normal)
            writer.setStyle(.init())
            writer.output += "\u{1b}[?47h".utf8
            writer.push(screen.active.keyboard)
        } else {
            writer.saveInactiveAlternate(screen.inactive, size: size)
        }
        writer.output += images.replay(alternate: screen.isAlternate)
        writer.draw(screen.active, command: (commandRunning, promptMarked))
        writer.output += images.replayedUpload
        let buffer = screen.active
        // The command line's start, while it's on the screen. At the pending wrap, it's where the next row starts.
        if var start = commandLineStart, start.row >= history.count {
            if start.column >= size.columns { (start.row, start.column) = (start.row + 1, 0) }
            if start.row - history.count < size.rows {
                writer.position(row: start.row - history.count, column: start.column, in: buffer)
                writer.output += "\u{1b}]133;B\u{7}".utf8
            }
        }
        // Origin mode homes the cursor, so it comes before the cursor is placed.
        if modes.origin { writer.setOrigin(top: buffer.scrollRegion.lowerBound) }
        let restoredSet = characterSets.active != characterSets.slots[characterSets.invoked]
        if restoredSet {
            // DECRC can restore a translation different from the invoked slot's designation.
            writer.setCharacterSets(characterSets)
            writer.restoreSaved(buffer.saved)
        }
        writer.position(row: buffer.row, column: buffer.column, in: buffer)
        if !followsText && buffer.column >= size.columns {
            // A control can leave the cursor at the pending wrap. Print the last character again in replace
            // mode with ASCII still active, unless a restored set is, then apply the controls.
            let row = screen[row: buffer.row]
            if !writer.reprint(endingBefore: size.columns, in: row, at: buffer.row, insert: false) {
                writer.moveToPendingWrap(overBlank: row[size.columns - 1], row: buffer.row, columns: size.columns,
                                         isAlternate: screen.isAlternate)
            }
        }
        writer.setModes(modes)
        if !restoredSet { writer.setCharacterSets(characterSets) }
        writer.setStyle(pen)
        if followsText {
            writer.reprint(endingBefore: buffer.column, in: screen[row: buffer.row], at: buffer.row,
                           insert: modes.insert)
            writer.setStyle(pen)
            // Without autowrap, a wide character that doesn't fit leaves the cursor on the last column, even
            // on a wide glyph's right half. Reprinting that glyph moves the client's cursor past it, and a
            // dropped wide character puts it back.
            if !modes.wraparound && buffer.column == size.columns - 1 { writer.output += "界".utf8 }
        } else {
            writer.endTextRun()
        }
        writer.output += parser.replayPrefix.utf8
        writer.output += parser.scanner.replayPrefix
        return writer.output
    }

    private struct ReplayWriter {
        let links: Links
        let openLink: UInt32
        /// The options of the shell's last A that the terminal keeps, such as `;redraw=1`, which each A the replay
        /// writes carries too.
        let promptOptions: String
        var output: [UInt8] = []
        /// Whether a command runs on the client, and whether its prompt still holds its mark, as the replay leaves them
        /// so far.
        var client = (running: false, promptMarked: false)
        private var currentStyle = Style()
        private var originTop = 0
        private let escape = "\u{1b}"
        private let csi = "\u{1b}["

        mutating func restoreSaved(_ saved: SavedCursor) {
            output += (escape + "8").utf8
            let link = currentStyle.link
            currentStyle = saved.pen
            currentStyle.link = link
        }

        mutating func saveInactiveAlternate(_ alternate: Buffer, size: Size) {
            let saved = alternate.saved
            guard saved != .init() || alternate.keyboard.count > 0 || openLink != 0 else { return }
            output += (csi + "?47h" + csi + "\(saved.row + 1);\(min(saved.column, size.columns - 1) + 1)H").utf8
            // The alternate screen is discarded on the way back, so a stand-in reaches the pending wrap.
            if saved.column >= size.columns { output += "x".utf8 }
            save(saved)
            push(alternate.keyboard)
            output += (csi + "?47l").utf8
        }

        /// A client restores only the colors and flags DECSC saved. It keeps the open link, underline style and
        /// underline color only if one of them was set when it saved, and shows a plain underline otherwise.
        /// So the program's open link is open for DECSC, unless the saved pen has a plain underline.
        private mutating func save(_ saved: SavedCursor) {
            var pen = saved.pen
            if pen.underline != .single { pen.link = openLink }
            setStyle(pen)
            designate(saved.characterSet, slot: 0)
            output += (escape + "7").utf8
            designate(.ascii, slot: 0)
        }

        mutating func push(_ keyboard: KeyboardStack) {
            for index in 0..<keyboard.count { output += (csi + ">\(keyboard.entries[index].rawValue)u").utf8 }
        }

        mutating func draw(_ buffer: Buffer, command: (running: Bool, promptMarked: Bool)) {
            // A replay describes this shell. The app may also show previous shells above it.
            let history = buffer.history
            let start = history.previousShellCount
            let count = history.currentShellCount
            let rows = buffer.visible
            let columns = buffer.size.columns
            func drawnRow(_ index: Int) -> Row { index < count ? history[start + index] : rows[index - count] }
            // Without history to scroll into place, the client's rows below the last with content, a mark or
            // the saved cursor are already blank. Leaving them out keeps a shorter client from scrolling.
            var drawn = count + rows.count
            if count == 0 {
                let last = rows.lastIndex { $0.isWrapped || $0.hasContent || $0.mark != nil } ?? 0
                drawn = max(last, min(buffer.saved.row, rows.count - 1)) + 1
            }
            setStyle(.init())
            output += (csi + "H").utf8
            var previous: Row?
            var lastMarked: Int?
            for index in 0..<drawn {
                let row = drawnRow(index)
                if index == 0 && row.isWrapped {
                    // The retained history can start in the middle of an evicted soft-wrapped line.
                    output += (csi + "\(columns)Gxx" + csi + "H").utf8
                    output += (buffer.size.rows == 1 ? csi + "3J" : csi + "M").utf8
                    output += (csi + "X").utf8
                }
                if let previous {
                    if row.isWrapped {
                        beginWrappedLine(after: previous, columns: columns)
                    } else {
                        clearRendition()
                        output += "\r\n".utf8
                    }
                }
                if let mark = row.mark {
                    self.mark(mark)
                    lastMarked = lastMarked ?? (index..<drawn).last { drawnRow($0).mark != nil }
                    if index == lastMarked { settle(command) }
                }
                draw(row)
                // A saved cursor can have scrolled into history. Save it while its row is visible.
                if index == min(buffer.saved.row, count + rows.count - 1) {
                    let saved = buffer.saved
                    let blank = saved.column < columns ? nil
                        : printToPendingWrap(in: row, at: min(index, rows.count - 1), columns: columns)
                    if saved.column < columns { output += (csi + "\(saved.column + 1)G").utf8 }
                    save(saved)
                    if let blank { erase(blank, columns: columns) }
                }
                previous = row
            }
            let region = buffer.scrollRegion
            if region != 0...(buffer.size.rows - 1) {
                output += (csi + "\(region.lowerBound + 1);\(region.upperBound + 1)r").utf8
            }
            if buffer.tabs != TabStops(columns: columns) {
                output += (csi + "3g").utf8
                for column in 0..<columns where buffer.tabs[column] {
                    output += (csi + "\(column + 1)G" + escape + "H").utf8
                }
                if buffer.tabs[columns] {
                    // DECSTBM homes the cursor, so the stop at the pending wrap is set from the first row.
                    output += (csi + "H").utf8
                    let blank = printToPendingWrap(in: rows[0], at: 0, columns: columns)
                    output += (escape + "H").utf8
                    if let blank { erase(blank, columns: columns) }
                }
            }
        }

        /// Marks the row the cursor starts as the shell did. A prompt's status comes from a command that starts and
        /// ends on its row, with 1 for one that failed. A command runs on the client after an output mark, and not after a prompt.
        private mutating func mark(_ mark: CommandMark) {
            switch mark {
            case .prompt(let failed):
                output += (escape + "]133;A" + promptOptions + "\u{7}").utf8
                client = (false, true)
                if let failed {
                    output += (escape + "]133;C\u{7}" + escape + (failed ? "]133;D;1\u{7}" : "]133;D;0\u{7}")).utf8
                    client = (false, false)
                }
            case .output:
                output += (escape + "]133;C\u{7}").utf8
                client.running = true
            }
        }

        /// At the last mark's row, where C and D change no mark, brings the client's command to this terminal's. Only A
        /// marks a prompt, so a client whose marks have no prompt left for a command's end stays without one, as this
        /// terminal does in effect, since its own prompt has scrolled out of history.
        private mutating func settle(_ command: (running: Bool, promptMarked: Bool)) {
            if client.promptMarked && !command.promptMarked || client.running && !command.running {
                // D ends a running command, and C then D one that isn't, so none runs and no prompt takes its end.
                output += (escape + (client.running ? "]133;D\u{7}" : "]133;C\u{7}" + escape + "]133;D\u{7}")).utf8
                client = (false, false)
            }
            if command.running && !client.running {
                output += (escape + "]133;C\u{7}").utf8
                client.running = true
            }
        }

        /// Writes the cells the row stores. The rest are blank in the default style, as the client's row already is.
        /// It reads the stored cells, so a character is written without a String of its own.
        private mutating func draw(_ row: Row) {
            var column = 0
            while column < row.length {
                let cell = row.stored(at: column)
                let style = row.style(of: cell, at: column)
                if cell.scalar != 0 {
                    setStyle(style)
                    if row.joinsPrevious(at: column) { endTextRun() }
                    if let cluster = row.clusters[column] { output += cluster.utf8 }
                    else if cell.scalar < 0x80 { output.append(UInt8(cell.scalar)) }
                    else { UTF8.encode(Unicode.Scalar(cell.scalar)!) { output.append($0) } }
                    column += max(1, cell.width)
                    continue
                }
                let start = column
                repeat { column += 1 }
                while column < row.length && row.stored(at: column).scalar == 0
                    && row.style(of: row.stored(at: column), at: column) == style
                if style != .init() {
                    setStyle(style)
                    output += (csi + "\(column - start)X").utf8
                }
                if column < row.length { output += (csi + "\(column + 1)G").utf8 }
            }
        }

        // VT marks a row as a continuation only when printing crosses the right edge.
        // A wide glyph at an empty last column wraps without filling that column. Erase the
        // new row before writing its real contents, since it holds the temporary glyph and,
        // if the wrap scrolled, the edge's background.
        private mutating func beginWrappedLine(after row: Row, columns: Int) {
            let edge = row[columns - 1]
            if edge.text.isEmpty && edge.width != 0 {
                output += (csi + "\(columns)G").utf8
                setStyle(edge.style)
                output += "界".utf8
            } else {
                let start = row.start(before: columns)
                let cell = row[start]
                output += (csi + "\(start + 1)G").utf8
                setStyle(cell.style)
                if cell.width == 0 { endTextRun() }
                output += cell.text.utf8
                clearRendition()
                output += "x".utf8
            }
            clearRendition()
            output += ("\r" + csi + "\(columns)X").utf8
        }

        /// Writes SGR 999, which no terminal defines, so it changes neither the style nor a pending wrap. It ends
        /// the run of text, so a combining mark or a regional indicator printed next starts its own cell instead of
        /// joining a glyph.
        mutating func endTextRun() { output += (csi + "999m").utf8 }

        mutating func setOrigin(top: Int) {
            output += (csi + "?6h").utf8
            originTop = top
        }

        mutating func position(row: Int, column: Int, in buffer: Buffer) {
            output += (csi + "\(row - originTop + 1);\(min(column, buffer.size.columns - 1) + 1)H").utf8
        }

        /// Prints the character that ends before `column` in the cursor's row again, in the client's active
        /// character set. Returns false over a blank, which has no character to print.
        /// The client's cursor is on `index`, the row's place on its screen. CUP moves along it, naming the
        /// row as well, since a terminal may move CHA's row by the top margin in origin mode.
        @discardableResult
        mutating func reprint(endingBefore column: Int, in row: Row, at index: Int, insert: Bool) -> Bool {
            guard column > 0 else { return false }
            let start = row.start(before: column)
            let cell = row[start]
            guard !cell.text.isEmpty else { return false }
            output += (csi + "\(index - originTop + 1);\(start + 1)H").utf8
            if insert { output += (csi + "\(max(1, cell.width))P").utf8 }
            setStyle(cell.style)
            if cell.width == 0 { endTextRun() }
            output += cell.text.utf8
            return true
        }

        /// Prints the last character in `row` again, or a stand-in over a blank, so the cursor waits at the
        /// pending wrap for DECSC or HTS. Returns the blank under a stand-in, for `erase` to restore after.
        private mutating func printToPendingWrap(in row: Row, at index: Int, columns: Int) -> Cell? {
            if reprint(endingBefore: columns, in: row, at: index, insert: false) { return nil }
            output += (csi + "\(columns)Gx").utf8
            return row[columns - 1]
        }

        private mutating func erase(_ blank: Cell, columns: Int) {
            output += (csi + "\(columns)G").utf8
            setStyle(blank.style)
            output += (csi + "X").utf8
        }

        /// Moves the cursor to the pending wrap over a blank last cell without changing its row. On the
        /// normal screen the cursor gets there on the alternate screen and keeps it on the way back. On the
        /// alternate screen only erasing the row or entering at the pending wrap leaves the cursor over a
        /// blank, so the row is all blank, and a stand-in is printed and erased with the row.
        mutating func moveToPendingWrap(overBlank blank: Cell, row: Int, columns: Int, isAlternate: Bool) {
            guard isAlternate else {
                output += (csi + "?47h" + csi + "\(row + 1);\(columns)Hx" + csi + "?47l").utf8
                return
            }
            output += "x".utf8
            setStyle(blank.style)
            output += (csi + "1K").utf8
        }

        /// Clears the rendition and keeps the open link, so a link isn't opened again at each row.
        private mutating func clearRendition() {
            var plain = Style()
            plain.link = currentStyle.link
            setStyle(plain)
        }

        /// A client gives a link without an id a new number each time it opens, so the replay gives each such
        /// link an id of its own, and text the link spans stays one link however often it reopens.
        mutating func setStyle(_ style: Style) {
            guard currentStyle != style else { return }
            var rendition = style
            rendition.link = currentStyle.link
            if currentStyle != rendition {
                output += csi.utf8
                output += style.renditionParameters(from: currentStyle).utf8
                output += "m".utf8
            }
            if currentStyle.link != style.link {
                output += escape.utf8
                output += "]8;".utf8
                if let link = links[style.link] {
                    output += "id=".utf8
                    if let id = link.id { output += id.utf8 } else {
                        output += Terminal.replayLinkIDPrefix.utf8
                        output += String(style.link).utf8
                    }
                    output += ";".utf8
                    output += link.uri.utf8
                } else {
                    output += ";".utf8
                }
                output += escape.utf8
                output += "\\".utf8
            }
            currentStyle = style
        }

        mutating func setModes(_ modes: Modes) {
            if modes.insert { output += (csi + "4h").utf8 }
            if modes.newLine { output += (csi + "20h").utf8 }
            if modes.applicationKeypad { output += (escape + "=").utf8 }
            if !modes.wraparound { output += (csi + "?7l").utf8 }
            if !modes.cursorVisible { output += (csi + "?25l").utf8 }
            for (enabled, code) in [(modes.applicationCursorKeys, 1), (modes.cursorBlink, 12),
                                    (modes.mouseTracking == .press, 1000), (modes.mouseTracking == .drag, 1002),
                                    (modes.mouseTracking == .all, 1003), (modes.sendFocus, 1004),
                                    (modes.mouseSGR, 1006), (modes.bracketedPaste, 2004),
                                    (modes.synchronizedOutput, 2026), (modes.reportAppearance, 2031)] where enabled {
                output += (csi + "?\(code)h").utf8
            }
            if let blink = modes.cursorBlinkOverride {
                // A style past 6 sets the blink alone, so a resumed client keeps its view's shape too.
                output += (csi + "\(modes.cursorShape?.style(blinking: blink) ?? (blink ? 7 : 8)) q").utf8
            }
        }

        mutating func setCharacterSets(_ sets: CharacterSets) {
            for slot in 0..<4 where sets.slots[slot] != .ascii {
                designate(sets.slots[slot], slot: slot)
            }
            switch sets.invoked {
            case 1: output += "\u{0e}".utf8
            case 2: output += (escape + "n").utf8
            case 3: output += (escape + "o").utf8
            default: break
            }
        }

        private mutating func designate(_ set: CharacterSet, slot: Int) {
            let final = switch set { case .ascii: "B"; case .lineDrawing: "0" }
            output += (escape + ["(", ")", "*", "+"][slot] + final).utf8
        }
    }
}
