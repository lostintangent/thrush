// Describe a screen in the same VT bytes a program would use to draw it. The client
// starts with a blank terminal of the same size. This path runs only when a reader resumes.
extension Terminal {
    /// A replay names a link without an id `thrush-replay-` and its number, so text that one opening spread
    /// across the screen stays one link on the client. Programs leave these ids to Thrush, since a client can't
    /// tell them from a program's own.
    package static let replayLinkIDPrefix = "thrush-replay-"

    package func replay() -> [UInt8] {
        var writer = ReplayWriter(links: screen.links, openLink: pen.link, promptOptions: prompt?.options ?? "")
        // A resumed client can keep the title, working directory, progress and colors a program set through a
        // reset, so the replay always sets the title, working directory and progress, and restores the theme's
        // colors before setting this program's. A reset gives the view back its pointer, so a shape needs setting
        // only when the program chose one.
        writer.write("\u{1b}]2;" + title + "\u{7}\u{1b}]7;" + workingDirectory + "\u{7}")
        writer.write("\u{1b}]9;4;" + String(progress?.state.number ?? 0) + ";" + String(progress?.percent ?? 0))
        writer.write("\u{7}")
        if !pointerShape.isEmpty { writer.write("\u{1b}]22;" + pointerShape + "\u{7}") }
        writer.write("\u{1b}]104\u{7}\u{1b}]110\u{7}\u{1b}]111\u{7}\u{1b}]112\u{7}")
        // A command can run on with its marks gone, so the client starts it, then erases the mark that starting left.
        // Otherwise a D with none running says the shell marks its commands, and ends nothing.
        if commandRunning {
            writer.write("\u{1b}]133;C\u{7}\u{1b}[2J")
            writer.client.running = true
        } else if marksCommands {
            writer.write("\u{1b}]133;D\u{7}")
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
            writer.draw(normal, command: (commandRunning, prompt != nil))
            writer.position(row: normal.row, column: normal.column, in: normal)
            writer.setStyle(.init())
            writer.write("\u{1b}[?47h")
            writer.push(screen.active.keyboard)
        } else {
            writer.saveInactiveAlternate(screen.inactive, size: size)
        }
        writer.output += images.replay(alternate: screen.isAlternate)
        writer.draw(screen.active, command: (commandRunning, prompt != nil))
        writer.output += images.replayedUpload
        let buffer = screen.active
        // The command line's start, while it's on the screen. At the pending wrap, it's where the next row starts.
        if var start = commandLineStart, start.row >= history.count {
            if start.column >= size.columns { (start.row, start.column) = (start.row + 1, 0) }
            if start.row - history.count < size.rows {
                writer.position(row: start.row - history.count, column: start.column, in: buffer)
                writer.write("\u{1b}]133;B\u{7}")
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
            if !modes.wraparound && buffer.column == size.columns - 1 { writer.write("界") }
        } else {
            writer.endTextRun()
        }
        writer.output += parser.replayPrefix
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

        mutating func write(_ text: String) { output += text.utf8 }

        private mutating func move(toColumn column: Int) { write(csi + "\(column + 1)G") }

        mutating func restoreSaved(_ saved: SavedCursor) {
            write(escape + "8")
            let link = currentStyle.link
            currentStyle = saved.pen
            currentStyle.link = link
        }

        mutating func saveInactiveAlternate(_ alternate: Buffer, size: Size) {
            let saved = alternate.saved
            guard saved != .init() || alternate.keyboard.count > 0 || openLink != 0 else { return }
            write(csi + "?47h" + csi + "\(saved.row + 1);\(min(saved.column, size.columns - 1) + 1)H")
            // The alternate screen is discarded on the way back, so a stand-in reaches the pending wrap.
            if saved.column >= size.columns { write("x") }
            save(saved)
            push(alternate.keyboard)
            write(csi + "?47l")
        }

        /// Some clients keep the open link through DECRC only if a link or an underline was set when the cursor was
        /// saved, so the program's open link is open for DECSC.
        private mutating func save(_ saved: SavedCursor) {
            var pen = saved.pen
            pen.link = openLink
            setStyle(pen)
            designate(saved.characterSet, slot: 0)
            write(escape + "7")
            designate(.ascii, slot: 0)
        }

        mutating func push(_ keyboard: KeyboardStack) {
            for index in 0..<keyboard.count { write(csi + ">\(keyboard.entries[index].rawValue)u") }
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
                let last = rows.indices.last {
                    $0 == buffer.saved.row || rows[$0].isWrapped || rows[$0].hasContent || rows[$0].mark != nil
                }
                drawn = (last ?? 0) + 1
            }
            setStyle(.init())
            write(csi + "H")
            var previous: Row?
            var lastMarked: Int?
            for index in 0..<drawn {
                let row = drawnRow(index)
                if index == 0 && row.isWrapped {
                    // The retained history can start in the middle of an evicted soft-wrapped line.
                    write(csi + "\(columns)Gxx" + csi + "H")
                    write(buffer.size.rows == 1 ? csi + "3J" : csi + "M")
                    write(csi + "X")
                }
                if let previous {
                    if row.isWrapped {
                        beginWrappedLine(after: previous, columns: columns)
                    } else {
                        clearRendition()
                        write("\r\n")
                    }
                }
                if let mark = row.mark {
                    self.mark(mark)
                    lastMarked = lastMarked ?? (index..<drawn).last { drawnRow($0).mark != nil }
                    if index == lastMarked { settle(command) }
                }
                draw(row)
                // A saved cursor can have scrolled into history. Save it while its row is visible.
                if index == buffer.saved.row {
                    let saved = buffer.saved
                    let blank = saved.column < columns ? nil
                        : printToPendingWrap(in: row, at: min(index, rows.count - 1), columns: columns)
                    if saved.column < columns { move(toColumn: saved.column) }
                    save(saved)
                    if let blank { erase(blank, columns: columns) }
                }
                previous = row
            }
            let region = buffer.scrollRegion
            if region != 0...(buffer.size.rows - 1) {
                write(csi + "\(region.lowerBound + 1);\(region.upperBound + 1)r")
            }
            if buffer.tabs != TabStops(columns: columns) {
                write(csi + "3g")
                for column in 0..<columns where buffer.tabs[column] {
                    write(csi + "\(column + 1)G" + escape + "H")
                }
                if buffer.tabs[columns] {
                    // DECSTBM homes the cursor, so the stop at the pending wrap is set from the first row.
                    write(csi + "H")
                    let blank = printToPendingWrap(in: rows[0], at: 0, columns: columns)
                    write(escape + "H")
                    if let blank { erase(blank, columns: columns) }
                }
            }
        }

        /// Marks the row the cursor starts as the shell did. A prompt's status comes from a command that starts and
        /// ends on its row. A command runs on the client after an output mark, and not after a prompt unless erased.
        private mutating func mark(_ mark: CommandMark) {
            switch mark {
            case .prompt(let status, let erased):
                write(escape + "]133;A" + promptOptions + "\u{7}")
                client = (false, true)
                if erased {
                    // ED from a running command's prompt row marks the prompt erased, through the rule `clear` meets.
                    clearRendition()
                    write("\u{1b}]133;C\u{7}\u{1b}[J")
                    client.running = true
                }
                if let status {
                    // Three writes, since concatenating the number costs a replay of many commands more.
                    write(erased ? "\u{1b}]133;D;" : "\u{1b}]133;C\u{7}\u{1b}]133;D;")
                    write(String(status))
                    write("\u{7}")
                    client = (false, false)
                }
            case .output:
                write(escape + "]133;C\u{7}")
                client.running = true
            }
        }

        /// At the last mark's row, where C and D change no mark, brings the client's command to this terminal's. Only A
        /// marks a prompt, so a client whose marks have no prompt left for a command's end stays without one, as this
        /// terminal does in effect, since its own prompt has scrolled out of history.
        private mutating func settle(_ command: (running: Bool, promptMarked: Bool)) {
            if client.promptMarked && !command.promptMarked || client.running && !command.running {
                // D ends a running command, and C then D one that isn't, so none runs and no prompt takes its end.
                write(escape + (client.running ? "]133;D\u{7}" : "]133;C\u{7}" + escape + "]133;D\u{7}"))
                client = (false, false)
            }
            if command.running && !client.running {
                write(escape + "]133;C\u{7}")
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
                    if let cluster = row.clusters[column] { write(cluster) }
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
                    write(csi + "\(column - start)X")
                }
                if column < row.length { move(toColumn: column) }
            }
        }

        // VT marks a row as a continuation only when printing crosses the right edge.
        // A wide glyph at an empty last column wraps without filling that column. Erase the
        // new row before writing its real contents, since it holds the temporary glyph and,
        // if the wrap scrolled, the edge's background.
        private mutating func beginWrappedLine(after row: Row, columns: Int) {
            let edge = row[columns - 1]
            if edge.text.isEmpty && edge.width != 0 {
                move(toColumn: columns - 1)
                setStyle(edge.style)
                write("界")
            } else {
                let start = row.start(before: columns)
                let cell = row[start]
                move(toColumn: start)
                setStyle(cell.style)
                write(cell.text)
                clearRendition()
                write("x")
            }
            clearRendition()
            write("\r" + csi + "\(columns)X")
        }

        /// Writes SGR 999, which no terminal defines, so it changes neither the style nor a pending wrap. It ends
        /// the run of text, so a combining mark or a regional indicator printed next starts its own cell instead of
        /// joining a glyph. A cursor move ends the run too, so text printed right after one needs none.
        mutating func endTextRun() { write(csi + "999m") }

        mutating func setOrigin(top: Int) {
            write(csi + "?6h")
            originTop = top
        }

        mutating func position(row: Int, column: Int, in buffer: Buffer) {
            write(csi + "\(row - originTop + 1);\(min(column, buffer.size.columns - 1) + 1)H")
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
            write(csi + "\(index - originTop + 1);\(start + 1)H")
            if insert { write(csi + "\(max(1, cell.width))P") }
            setStyle(cell.style)
            write(cell.text)
            return true
        }

        /// Prints the last character in `row` again, or a stand-in over a blank, so the cursor waits at the
        /// pending wrap for DECSC or HTS. Returns the blank under a stand-in, for `erase` to restore after.
        private mutating func printToPendingWrap(in row: Row, at index: Int, columns: Int) -> Cell? {
            if reprint(endingBefore: columns, in: row, at: index, insert: false) { return nil }
            write(csi + "\(columns)Gx")
            return row[columns - 1]
        }

        private mutating func erase(_ blank: Cell, columns: Int) {
            move(toColumn: columns - 1)
            setStyle(blank.style)
            write(csi + "X")
        }

        /// Moves the cursor to the pending wrap over a blank last cell without changing its row. On the
        /// normal screen the cursor gets there on the alternate screen and keeps it on the way back. On the
        /// alternate screen only erasing the row or entering at the pending wrap leaves the cursor over a
        /// blank, so the row is all blank, and a stand-in is printed and erased with the row.
        mutating func moveToPendingWrap(overBlank blank: Cell, row: Int, columns: Int, isAlternate: Bool) {
            guard isAlternate else {
                write(csi + "?47h" + csi + "\(row + 1);\(columns)Hx" + csi + "?47l")
                return
            }
            write("x")
            setStyle(blank.style)
            write(csi + "1K")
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
                write(csi)
                write(style.renditionParameters(from: currentStyle))
                write("m")
            }
            if currentStyle.link != style.link {
                // Each part goes straight into the output, since joining them first builds a String for every link.
                write("\u{1b}]8;")
                if let link = links[style.link] {
                    write("id=")
                    if let id = link.id { write(id) } else {
                        write(Terminal.replayLinkIDPrefix)
                        write(String(style.link))
                    }
                    write(";")
                    write(link.uri)
                } else {
                    write(";")
                }
                write("\u{1b}\\")
            }
            currentStyle = style
        }

        mutating func setModes(_ modes: Modes) {
            if modes.insert { write(csi + "4h") }
            if modes.newLine { write(csi + "20h") }
            if modes.applicationKeypad { write(escape + "=") }
            if !modes.wraparound { write(csi + "?7l") }
            if !modes.cursorVisible { write(csi + "?25l") }
            for (enabled, code) in [(modes.applicationCursorKeys, 1), (modes.cursorBlink, 12),
                                    (modes.mouseTracking == .press, 1000), (modes.mouseTracking == .drag, 1002),
                                    (modes.mouseTracking == .all, 1003), (modes.sendFocus, 1004),
                                    (modes.mouseSGR, 1006), (modes.bracketedPaste, 2004),
                                    (modes.synchronizedOutput, 2026), (modes.reportAppearance, 2031)] where enabled {
                write(csi + "?\(code)h")
            }
            if let blink = modes.cursorBlinkOverride {
                // A style past 6 sets the blink alone, so a resumed client keeps its view's shape too.
                write(csi + "\(modes.cursorShape?.style(blinking: blink) ?? (blink ? 7 : 8)) q")
            }
        }

        mutating func setCharacterSets(_ sets: CharacterSets) {
            for slot in 0..<4 where sets.slots[slot] != .ascii {
                designate(sets.slots[slot], slot: slot)
            }
            switch sets.invoked {
            case 1: write("\u{0e}")
            case 2: write(escape + "n")
            case 3: write(escape + "o")
            default: break
            }
        }

        private mutating func designate(_ set: CharacterSet, slot: Int) {
            let final = switch set { case .ascii: "B"; case .lineDrawing: "0" }
            write(escape + ["(", ")", "*", "+"][slot] + final)
        }
    }
}
