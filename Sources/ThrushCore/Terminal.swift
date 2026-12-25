// Owns the parser, screen and modes for one shell. Each chunk of output advances that
// state and returns any reply bytes the caller needs to send back to the shell.

/// A terminal emulator that applies shell output to a screen and encodes a person's input for the shell.
public struct Terminal: Sendable {
    /// The terminal’s visible dimensions in character cells.
    public struct Size: Equatable, Sendable {
        /// The number of visible character columns, with a minimum of two.
        public let columns: Int
        /// The number of visible character rows.
        public let rows: Int

        /// Creates a grid from positive dimensions, rounding a single column up to two for wide characters.
        package init(columns: Int, rows: Int) {
            precondition(columns > 0 && rows > 0, "Terminal dimensions must be positive")
            self.columns = max(2, columns)
            self.rows = rows
        }
    }

    /// The cursor's shape. A view draws the one it's given until the program asks for its own.
    public enum CursorShape: String, Sendable {
        /// A box that fills the cursor's cell.
        case block
        /// A line under the cursor's cell.
        case underline
        /// A thin line at the cursor cell's leading edge.
        case bar

        /// DECSCUSR counts each shape twice from 1, blinking and then steady.
        init?(style: Int) {
            switch style {
            case 1, 2: self = .block
            case 3, 4: self = .underline
            case 5, 6: self = .bar
            default: return nil
            }
        }

        func style(blinking: Bool) -> Int {
            switch self {
            case .block: blinking ? 1 : 2
            case .underline: blinking ? 3 : 4
            case .bar: blinking ? 5 : 6
            }
        }
    }

    package struct Modes: Equatable, Sendable {
        package var applicationCursorKeys = false
        package var applicationKeypad = false
        package var bracketedPaste = false
        package var cursorVisible = true
        package var cursorBlink = false
        /// The shape chosen by DECSCUSR, or nil for the view's.
        package var cursorShape: CursorShape?
        /// The blink chosen by DECSCUSR, or nil for the default, with DECSET 12 beneath it.
        package var cursorBlinkOverride: Bool?
        package var mouseTracking: MouseTracking = .off
        package var mouseSGR = false
        package var sendFocus = false
        var synchronizedOutputID: UInt64?
        package var synchronizedOutput: Bool { synchronizedOutputID != nil }
        /// DECOM counts rows from the top margin and keeps the cursor within the scroll region.
        package var origin = false
        /// IRM shifts the rest of the row right before each printed character.
        package var insert = false
        /// DECAWM moves printing to the next row at the right margin. Off, it overwrites the last column.
        package var wraparound = true
        /// LNM makes LF, VT and FF also return to the first column.
        var newLine = false
        /// Mode 2031 asks the app to report each change between a dark and a light theme.
        package var reportAppearance = false
    }

    /// Whether the app's theme is dark or light. The raw value is the parameter of its report.
    package enum Appearance: Int, Sendable {
        case dark = 1
        case light = 2

        /// DSR 997 answers DECDSR 996 and reports each change while mode 2031 is set.
        var report: String { "\u{1b}[?997;\(rawValue)n" }
    }

    /// The current dimensions of the visible grid in character cells.
    package var size: Size { screen.size }
    /// The colors of the app's theme, which show wherever the program hasn't set its own.
    ///
    /// Set this when the app changes theme. Stored cells retain their original color indices.
    package var palette: Palette {
        didSet { if oldValue != palette { generation &+= 1 } }
    }
    /// The cursor color of the app's theme, which shows unless the program set its own.
    package var cursorColor: RGB {
        didSet { if oldValue != cursorColor { generation &+= 1 } }
    }
    /// Whether the app shows the terminal with keyboard focus. A program that sets mode 1004 hears it
    /// right away, then hears each change the app sends as ``Input/focus(_:)``. Resets keep it.
    package var isFocused = false
    /// Whether the app's theme is dark or light. A program can ask with DECDSR 996, and one that sets
    /// mode 2031 hears each change the app sends as ``Input/appearance(_:)``. It's unknown until the app
    /// supplies it, so a headless terminal leaves the question unanswered. Resets keep it.
    package var appearance: Appearance?
    /// A cell's size in the view's device pixels, which a program asks for with XTWINOPS 16 to draw images that fit
    /// cells. It's unknown until the app supplies it, so a headless terminal leaves the question unanswered. Resets
    /// keep it.
    package var cellPixels: (width: Int, height: Int)?

    /// Records whether the app shows the terminal with keyboard focus. Returns the report to send when focus
    /// changes, which only a program that set mode 1004 hears.
    package mutating func setFocused(_ focused: Bool) -> Input? {
        guard focused != isFocused else { return nil }
        isFocused = focused
        return .focus(focused)
    }

    /// Takes the colors of the app's theme. Its background decides whether the theme is dark or light, whatever
    /// colors the program set. Returns the report to send when that flips, which only a program that set mode
    /// 2031 hears.
    package mutating func setPalette(_ palette: Palette, cursor: RGB) -> Input? {
        self.palette = palette
        cursorColor = cursor
        let appearance: Appearance = palette.background.isDark ? .dark : .light
        guard appearance != self.appearance else { return nil }
        self.appearance = appearance
        return .appearance(appearance)
    }

    /// The colors the program set over the app's theme. They last until the program restores them,
    /// so a theme change or a resume never changes them.
    package private(set) var programColors = ProgramColors()
    package private(set) var modes = Modes()
    private(set) var parser = Parser()
    /// The completed window title. An empty title asks the app to use its default.
    package private(set) var title = ""
    /// The file URL of the directory the shell reports it's in with OSC 7, such as `file://host/Users/me`, as it
    /// sent it. An empty one means it hasn't reported one.
    package private(set) var workingDirectory = ""
    /// How far the program says a long task has come, which it reports with OSC 9;4.
    package private(set) var progress: TerminalProgress?
    /// The shape the program gives the pointer over the terminal with OSC 22, as a CSS cursor name such as
    /// `ew-resize`. An empty one leaves the view its own, and a view shows a name it can't draw as its own too.
    package private(set) var pointerShape = ""
    /// Whether the shell has started a command that hasn't ended, as it marks them with OSC 133. A reset keeps it,
    /// since the command that reset is still running.
    package private(set) var commandRunning = false
    /// Whether the shell marks its commands, which it shows by starting or ending one with OSC 133. A D with no command
    /// running counts, since zsh and bash 4.4 end the last command before every prompt, the first included. bash 3.2
    /// marks only its prompts, and fish only ends a command it ran. A new shell starts without it, and a replay sends
    /// it again.
    package private(set) var marksCommands = false
    /// The prompt the shell last started, from A until its command ends, so the end can say there whether the command
    /// failed. RIS forgets it.
    package private(set) var prompt: Prompt?
    /// Whether the shell waits at a prompt it draws again whole at a new width, so a resize keeps the prompt's rows
    /// for it, and the shell is sure to draw for a new grid however long its prompt takes.
    package var keepsPromptRows: Bool { !commandRunning && prompt?.redraws == true }
    /// Whether the shell's line editor reads its line, so a command typed now lands after its prompt. The line editor
    /// turns on bracketed paste as it starts, as zsh and bash 5.1 do at every prompt, or draws a prompt after its mark.
    /// A mark a hook prints may come before the line editor does, while the terminal would still echo typing above it.
    package var showsPrompt: Bool { modes.bracketedPaste || prompt != nil && cursorColumn > 0 }
    /// Whether the shell waits at the prompt it last marked, from its A until its command starts, and marks its
    /// commands, so a command typed now starts and ends where the app hears it.
    package var isAtPrompt: Bool { marksCommands && prompt != nil && !commandRunning }
    /// Where the command line starts, which the shell marks with OSC 133 B as its prompt ends. Its row counts the rows
    /// history has dropped too, so it stays with its text. A, C, a resize and RIS forget it, and zsh, whose prompt ends
    /// with B, marks it again each time it draws the prompt.
    private var commandLine: (row: Int, column: Int)?
    /// What the last write made happen, for the app to hear once.
    package internal(set) var events = Events()
    private(set) var screen: Screen
    /// The images each buffer keeps for its placeholders, and one still arriving.
    private(set) var images = Images()
    private(set) var pen = Style()
    private(set) var characterSets = CharacterSets()
    /// Advances with every change a view would show, so a view that has drawn one generation can skip it.
    package private(set) var generation: UInt64 = 0
    // Printed text runs up to the cursor until a control function is performed. Until then a combining
    // mark or the rest of an emoji sequence joins the last character, and REP repeats it. A sequence that
    // is incomplete or ignored keeps the run.
    private(set) var followsText = false

    /// The history limits a terminal takes. Past 10,000 rows, a resize's reflow outgrows a frame in a browser.
    package static let historyLimits = 0...10_000

    /// Creates a terminal with a blank normal screen and the colors of the app's theme, whose normal screen keeps up
    /// to `historyLimit` rows of history.
    package init(size: Size, palette: Palette = .default, cursorColor: RGB = .white, historyLimit: Int = 1_000) {
        precondition(Self.historyLimits.contains(historyLimit), "History keeps from 0 to 10,000 rows")
        self.init(screen: Screen(size: size, historyLimit: historyLimit), palette: palette, cursorColor: cursorColor)
    }

    /// Out of line, so `init(size:)` and `restart` share one copy of the terminal's setup.
    @inline(never)
    private init(screen: Screen, palette: Palette, cursorColor: RGB) {
        self.screen = screen
        self.palette = palette
        self.cursorColor = cursorColor
    }

    /// Starts a replacement shell at the top of a blank grid, with the previous shell's normal screen in history.
    /// History then keeps up to `historyLimit` rows, or as many as it kept before without one.
    package mutating func startNewShell(at size: Size, historyLimit: Int? = nil) {
        restart(at: size, historyLimit: historyLimit, includingCurrentShell: true)
    }

    /// A replay supplies the current shell's history and screen. Previous shells belong to the app. History then
    /// keeps up to `historyLimit` rows, or as many as it kept before without one.
    package mutating func prepareForReplay(at size: Size, historyLimit: Int? = nil) {
        restart(at: size, historyLimit: historyLimit, includingCurrentShell: false)
    }

    private mutating func restart(at size: Size, historyLimit: Int?, includingCurrentShell: Bool) {
        let historyLimit = historyLimit ?? screen.normal.history.limit
        precondition(Self.historyLimits.contains(historyLimit), "History keeps from 0 to 10,000 rows")
        let nextScreen = screen.startingShell(at: size, historyLimit: historyLimit,
                                              includingCurrentShell: includingCurrentShell)
        var next = Self(screen: nextScreen, palette: palette, cursorColor: cursorColor)
        next.isFocused = isFocused
        next.appearance = appearance
        next.cellPixels = cellPixels
        next.generation = generation &+ 1
        self = next
    }

    /// Applies a chunk of shell output and returns the terminal's reply, the bytes that answer any
    /// queries in it, to send back to the shell.
    ///
    /// UTF-8 characters and escape sequences can span calls. An empty reply means the chunk asked
    /// nothing. Forward nonempty replies in arrival order.
    package mutating func write(_ bytes: some Sequence<UInt8>) -> [UInt8] {
        if let reply = bytes.withContiguousStorageIfAvailable({ write($0.span) }) { return reply }
        let copy = Array(bytes)
        return write(copy.span)
    }

    /// Apply a borrowed network or replay buffer synchronously without copying it.
    ///
    /// The parser reads the chunk as text to print and functions to perform.
    package mutating func write(_ bytes: Span<UInt8>) -> [UInt8] {
        events = Events()
        var reply: [UInt8] = []
        var index = 0
        while let token = parser.next(in: bytes, from: &index) {
            switch token {
            case .text(let text): print(text, from: bytes)
            case .function(.csi(.graphicRendition)):
                // SGR never touches the screen. It only changes the pen the next text prints with,
                // and reads a whole header's parameters straight from the chunk.
                parser.parameters.withBytes(in: bytes) { pen.applySGR($0) }
                followsText = false
            case .function(let function): perform(function, in: bytes, reply: &reply)
            }
        }
        return reply
    }

    /// Resizes the grid, reflowing normal-screen history at soft wraps and clipping the alternate screen.
    ///
    /// Send the same effective size to the PTY so the shell can redraw at the new dimensions.
    /// While the shell waits at a prompt it draws again whole, the rows from the prompt's start down to the cursor
    /// keep their count and only their cells are cut or extended. zsh moves up by the rows its prompt took at the old
    /// width before it draws it again, so a reflowed prompt would send it onto the wrong row. The command line's start
    /// is forgotten, and zsh marks it again as it draws the prompt.
    package mutating func resize(to size: Size) {
        guard size != screen.size else { return }
        let cursor = history.count + screen.row
        let promptRow = keepsPromptRows ? command(from: cursor, older: true) : nil
        screen.resize(to: size, keepingRowsAbove: cursor - (promptRow ?? cursor))
        commandLine = nil
        // Narrowing can clamp the cursor and reflow can move its line. A replay continues a run of text by printing
        // the character before the cursor again, so the run survives only where that leaves the cursor where it is
        // and needs no SGR or character set after it: a character in the pen and character set ending at the cursor.
        if followsText, let (column, cell) = precedingCharacter {
            followsText = !cell.text.isEmpty && cell.style == pen && column + cell.width == screen.column
                && cell.text.unicodeScalars.allSatisfy { characterSets.active.translate($0) == $0 }
        } else {
            followsText = false
        }
        generation &+= 1
    }

    /// Resizes a copy that draws only its screen, as a view does before the program answers a new grid. History the
    /// new screen can't take is left out rather than reflowed, so the copy costs what its screen does however long
    /// its history is.
    package mutating func resizeScreen(to size: Size) {
        guard size != screen.size else { return }
        screen.keepHistoryForScreen(resizingTo: size)
        resize(to: size)
    }

    /// Returns the text in a zero-based visible row, preserving printed spaces and omitting unused trailing cells.
    ///
    /// The top row is zero. The index must be less than `size.rows` and nonnegative.
    package func text(inRow row: Int) -> String {
        precondition((0..<size.rows).contains(row), "Row must be inside the visible grid")
        return screen[row: row].text
    }

    /// The screen the program shows as text: the alternate screen while it shows, or else the normal screen's rows,
    /// without history. Each row is a line, read as a copy reads it without its trailing spaces, that ends in a line
    /// break, and the blank rows after the last text are left out, so a blank screen reads as "".
    package func screenText() -> String {
        var text: [UInt8] = []
        // Where the last row with text ends, with its line break.
        var end = 0
        for row in history.count..<rowCount {
            let start = text.count
            text += self.text(in: Selection(anchor: .init(row: row, column: 0),
                                            head: .init(row: row, column: size.columns - 1))).utf8
            while text.count > start && text.last == UInt8(ascii: " ") { text.removeLast() }
            if text.count > start { end = text.count + 1 }
            text.append(UInt8(ascii: "\n"))
        }
        text.removeLast(text.count - end)
        return String(decoding: text, as: UTF8.self)
    }

    /// A copy for a reader to hold while this terminal goes on writing, as a view holds the one it draws. It shares
    /// the rows and history, and the next write copies only the rows it changes and the page of history a line scrolls
    /// into. Whatever else the copy shared, the next write would copy whole, so it leaves out what only writing needs:
    /// a sequence still arriving, which can hold megabytes of an OSC 52 copy, as the last write's events can, the ring
    /// the screen's rows turn in, and the bookkeeping that numbers new links.
    ///
    /// A copy is for reading. Writing to it, replaying from it or starting a shell in it isn't supported.
    package consuming func snapshot() -> Terminal {
        parser = Parser()
        events = Events()
        screen.keepForReading()
        images.keepForReading()
        return consume self
    }

    // MARK: Reading

    /// The screen's rows, top to bottom.
    package var rows: [Row] { screen.active.visible }
    /// The rows above the screen, oldest first. The alternate buffer keeps none.
    package var history: History { screen.active.history }
    /// History's rows and the screen's, which ``row(atAbsoluteIndex:)`` counts through.
    package var rowCount: Int { screen.active.history.count + screen.size.rows }
    /// The normal buffer's rows, even while the alternate buffer shows.
    package var normalRows: [Row] { screen.normal.visible }
    /// The normal buffer's history, even while the alternate buffer shows.
    package var normalHistory: History { screen.normal.history }
    /// A copy for reading the normal buffer through, even while the alternate buffer shows.
    var showingNormal: Terminal {
        var copy = self
        copy.screen.showNormalForReading()
        return copy
    }
    package var cursorRow: Int { screen.row }
    /// The cursor's column, which is one past the last while a wrap is pending.
    package var cursorColumn: Int { screen.column }
    package var isAlternate: Bool { screen.isAlternate }
    /// The cell where the command line the shell waits at starts, in absolute rows, or nil when the shell marked none,
    /// a command has started since or the alternate screen shows.
    package var commandLineStart: Viewport.Cell? {
        guard let commandLine, !screen.isAlternate, commandLine.row &- history.evictedRows >= 0 else { return nil }
        return Viewport.Cell(row: commandLine.row &- history.evictedRows, column: commandLine.column)
    }
    /// How many times RIS has started the screens over. Rows, links and their numbers after one are new.
    package var resets: UInt64 { screen.resets }

    /// Zero is the oldest row in history, and the screen's rows follow it. Out of line, so the finder, hit testing
    /// and the viewport's lines share one copy.
    @inline(never)
    package func row(atAbsoluteIndex index: Int) -> Row {
        let history = screen.active.history.count
        return index < history ? screen.active.history[index] : screen[row: index - history]
    }

    /// The link a cell's text belongs to.
    package func link(for style: Style) -> Link? { screen.links[style.link] }

    /// The image with `id` in the buffer that shows, which its placeholders draw.
    package func image(_ id: UInt32) -> Image? { images.image(id, alternate: screen.isAlternate) }

    /// Text prints in runs only when each character lands in the next cell as itself. Insert mode,
    /// disabled autowrap and a character set other than ASCII print one character at a time.
    private var printsInRuns: Bool { modes.wraparound && !modes.insert && characterSets.active == .ascii }

    /// Prints a run of ASCII from the chunk or the glyphs the parser decoded.
    @inline(__always)
    private mutating func print(_ text: Parser.Text, from bytes: Span<UInt8>) {
        guard printsInRuns else { return printEach(text, from: bytes) }
        switch text {
        case .ascii(let run):
            screen.print(bytes.extracting(run), pen: pen)
            followsText = true
        case .glyphs(let count):
            screen.print(parser.glyphs.span.extracting(..<count), pen: pen, joinsPrevious: &followsText)
        }
        generation &+= 1
    }

    /// Prints one character at a time through the active character set, in insert mode or with autowrap off.
    private mutating func printEach(_ text: Parser.Text, from bytes: Span<UInt8>) {
        func print(_ scalar: Unicode.Scalar) {
            let scalar = characterSets.active.translate(scalar)
            let width = ColumnWidth.of(scalar)
            screen.print(scalar, width: width, pen: pen, wraparound: modes.wraparound, insert: modes.insert,
                         joinsPrevious: followsText)
            followsText = width > 0 || followsText
            generation &+= 1
        }
        switch text {
        case .ascii(let run):
            for index in run { print(Unicode.Scalar(bytes[index])) }
        case .glyphs(let count):
            for index in 0..<count {
                if let scalar = Unicode.Scalar(StoredCell(glyph: parser.glyphs[index]).scalar) { print(scalar) }
            }
        }
    }

    /// Performs one named function, which ends the text run.
    @inline(__always)
    private mutating func perform(_ function: ControlFunction, in chunk: Span<UInt8>, reply: inout [UInt8]) {
        switch function {
        case .c0(let function): perform(function)
        case .escape(let function): perform(function)
        case .designate(let set, let slot): characterSets.designate(set, slot: slot)
        case .csi(let function): perform(function, in: chunk, reply: &reply)
        case .osc(let function): perform(function, reply: &reply)
        case .dcs(let function): perform(function, reply: &reply)
        case .apc(let function): perform(function, reply: &reply)
        case .unsupported: break
        }
        followsText = false
    }

    // Each family's functions that change the screen advance the frame generation together at the end.

    private mutating func perform(_ function: ControlFunction.C0) {
        switch function {
        case .bell:
            events.bells += 1
            return
        case .backspace: backspace()
        case .horizontalTab: tab(1, forward: true)
        case .lineFeed, .verticalTab, .formFeed:
            if modes.newLine { screen.move(toColumn: 0) }
            lineFeed()
        case .carriageReturn: screen.move(toColumn: 0)
        case .shiftIn:
            characterSets.invoke(0)
            return
        case .shiftOut:
            characterSets.invoke(1)
            return
        }
        generation &+= 1
    }

    private mutating func perform(_ function: ControlFunction.Escape) {
        switch function {
        case .lockingShift1Right:
            characterSets.invoke(1)
            return
        case .lockingShift2, .lockingShift2Right:
            characterSets.invoke(2)
            return
        case .lockingShift3, .lockingShift3Right:
            characterSets.invoke(3)
            return
        case .selectDefaultCharacterSet, .selectUTF8:
            characterSets.invoke(0)
            characterSets.designate(.ascii, slot: 0)
            return
        case .saveCursor:
            saveCursor()
            return
        case .restoreCursor: restoreCursor()
        case .applicationKeypad, .numericKeypad:
            modes.applicationKeypad = function == .applicationKeypad
            return
        case .index:
            endPendingWrap()
            index()
        case .nextLine:
            screen.move(toColumn: 0)
            index()
        case .tabSet:
            screen.tabs.set(screen.column)
            return
        case .reverseIndex:
            // RI moves up a row, or scrolls the region down at its top margin.
            endPendingWrap()
            if screen.row == screen.scrollRegion.lowerBound {
                screen.scroll(screen.scrollRegion, down: 1, style: pen.eraseStyle)
            } else {
                screen.move(toRow: screen.row - 1)
            }
        case .fullReset: fullReset()
        }
        generation &+= 1
    }

    /// Reads the parser's parameters, from the chunk when the header arrived whole.
    private mutating func perform(_ function: ControlFunction.CSI, in chunk: Span<UInt8>, reply: inout [UInt8]) {
        @inline(__always) func parameter(_ index: Int, default fallback: Int = 0) -> Int {
            parser.parameters.value(index, in: chunk, default: fallback)
        }
        switch function {
        case .insertCharacters:
            endPendingWrap()
            screen.shift(inRow: screen.row, from: screen.column, by: parameter(0, default: 1), style: pen.eraseStyle)
        case .cursorUp: screen.move(toRow: row(above: parameter(0, default: 1)), column: screen.column)
        case .cursorDown: screen.move(toRow: row(below: parameter(0, default: 1)), column: screen.column)
        case .cursorForward, .columnRelative:
            screen.move(toRow: screen.row, column: screen.column + parameter(0, default: 1))
        case .cursorBackward:
            // A pending wrap still measures CUB from the last column.
            screen.move(toRow: screen.row, column: min(screen.column, size.columns - 1) - parameter(0, default: 1))
        case .cursorNextLine: screen.move(toRow: row(below: parameter(0, default: 1)), column: 0)
        case .cursorPrecedingLine: screen.move(toRow: row(above: parameter(0, default: 1)), column: 0)
        case .cursorColumn, .columnAbsolute:
            screen.move(toRow: screen.row, column: parameter(0, default: 1) - 1)
        case .repeatPrecedingCharacter:
            // REP repeats a character only when it was printed right before the sequence.
            guard followsText else { return }
            repeatPrecedingCharacter(parameter(0, default: 1))
        case .rowAbsolute:
            position(row: parameter(0, default: 1) - 1, column: screen.column)
        case .rowRelative:
            // Unlike CUD, VPR passes the bottom margin, unless origin mode keeps the cursor within it.
            position(row: screen.row - originTop + parameter(0, default: 1), column: screen.column)
        case .cursorPosition, .horizontalVerticalPosition:
            position(row: parameter(0, default: 1) - 1, column: parameter(1, default: 1) - 1)
        case .forwardTab: tab(parameter(0, default: 1), forward: true)
        case .backwardTab: tab(parameter(0, default: 1), forward: false)
        case .tabClear:
            // TBC 0 clears the stop at the cursor and TBC 3 clears every stop.
            switch parameter(0) {
            case 0: screen.tabs.set(screen.column, false)
            case 3: screen.tabs.removeAll()
            default: break
            }
            return
        case .eraseInDisplay, .selectiveEraseInDisplay:
            if parameter(0) == 3 {
                eraseHistory()
            } else if let range = EraseRange(rawValue: parameter(0)) {
                eraseDisplay(range)
            }
        case .eraseInLine, .selectiveEraseInLine:
            if let range = EraseRange(rawValue: parameter(0)) { eraseLine(range) }
        case .insertLines, .deleteLines:
            // IL and DL act only inside the scroll region, and return to the first column there.
            endPendingWrap()
            guard screen.scrollRegion.contains(screen.row) else { break }
            let rows = screen.row...screen.scrollRegion.upperBound, count = parameter(0, default: 1)
            if function == .insertLines { screen.scroll(rows, down: count, style: pen.eraseStyle) }
            else { screen.scroll(rows, up: count, style: pen.eraseStyle) }
            screen.move(toColumn: 0)
        case .deleteCharacters:
            endPendingWrap()
            screen.shift(inRow: screen.row, from: screen.column, by: -parameter(0, default: 1), style: pen.eraseStyle)
        case .scrollUp:
            // SU never moves rows into history. A scroll can bring text beside a blank last cell under a
            // pending wrap. A replay reaches that pending wrap from the alternate screen, so on the alternate
            // screen itself SU and SD end it.
            if screen.isAlternate { endPendingWrap() }
            screen.scroll(screen.scrollRegion, up: parameter(0, default: 1), style: pen.eraseStyle)
        case .scrollDown:
            // Unlike SU, SD opens rows in the default background rather than the pen's.
            if screen.isAlternate { endPendingWrap() }
            screen.scroll(screen.scrollRegion, down: parameter(0, default: 1), style: Style())
        case .eraseCharacters:
            // ECH blanks cells from the cursor without moving it or the cells after them.
            endPendingWrap()
            screen.erase(screen.column..<(screen.column + parameter(0, default: 1)), inRow: screen.row,
                         style: pen.eraseStyle)
        case .primaryDeviceAttributes:
            // DA1 identifies a VT100 with the Advanced Video Option.
            if parameter(0) == 0 { reply += "\u{1b}[?1;2c".utf8 }
            return
        case .secondaryDeviceAttributes:
            // DA2 reports terminal type 0 (VT100), firmware version 276 and ROM cartridge 0.
            if parameter(0) == 0 { reply += "\u{1b}[>0;276;0c".utf8 }
            return
        case .requestVersion:
            // XTVERSION answers with the name alone, so a program can tell it's in Thrush where DA2 answers as xterm.
            if parameter(0) == 0 { reply += "\u{1b}P>|Thrush\u{1b}\\".utf8 }
            return
        case .setMode, .resetMode:
            setModes(enabled: function == .setMode, in: chunk)
            return
        case .setPrivateMode, .resetPrivateMode:
            setPrivateModes(enabled: function == .setPrivateMode, in: chunk, reply: &reply)
            return
        case .graphicRendition:
            // Write gives SGR to the pen.
            return
        case .deviceStatusReport:
            // DSR 5 asks whether the terminal is working, and DSR 6 asks for the cursor position, which CPR
            // counts from 1.
            switch parameter(0) {
            case 5: reply += "\u{1b}[0n".utf8
            case 6: reply += "\u{1b}[\(screen.row - originTop + 1);\(screen.column + 1)R".utf8
            default: break
            }
            return
        case .privateDeviceStatusReport:
            // DECDSR 6 asks for the cursor position, which DECXCPR reports as CPR does, and 996 asks whether
            // the theme is dark or light.
            switch parameter(0) {
            case 6: reply += "\u{1b}[?\(screen.row - originTop + 1);\(screen.column + 1)R".utf8
            case 996: if let appearance { reply += appearance.report.utf8 }
            default: break
            }
            return
        case .windowOperation:
            // XTWINOPS 16 asks for a cell's size in pixels, which XTWINOPS 6 reports as the height and then the width.
            if parameter(0) == 16, let cellPixels { reply += "\u{1b}[6;\(cellPixels.height);\(cellPixels.width)t".utf8 }
            return
        case .requestMode, .requestPrivateMode:
            // DECRPM answers DECRQM with the mode number and its state.
            let mode = parameter(0)
            let isPrivate = function == .requestPrivateMode
            let state = isPrivate ? privateModeState(mode) : modeState(mode)
            reply += "\u{1b}[\(isPrivate ? "?" : "")\(mode);\(state.rawValue)$y".utf8
            return
        case .cursorStyle: setCursorStyle(parameter(0))
        case .softReset: softReset()
        case .scrollMargins:
            let top = parameter(0, default: 1)
            let bottom = min(parameter(1, default: size.rows), size.rows)
            guard top < bottom else { return }
            screen.scrollRegion = (top - 1)...(bottom - 1)
            position(row: 0, column: 0)
        case .saveCursor:
            saveCursor()
            return
        case .restoreCursor: restoreCursor()
        case .queryKeyboardFlags, .pushKeyboardFlags, .popKeyboardFlags, .setKeyboardFlags:
            performKeyboard(function, in: chunk, reply: &reply)
            return
        }
        generation &+= 1
    }

    /// Reads the parser's payload. Only program colors and the pointer's shape change what a view shows.
    private mutating func perform(_ function: ControlFunction.OSC, reply: inout [UInt8]) {
        switch function {
        case .setIconAndWindowTitle, .setWindowTitle: title = parser.payload.text
        case .workingDirectory:
            // Only a file URL names a directory, so any other scheme, or none, changes nothing.
            let url = parser.payload.bytes
            if url.isEmpty || url.starts(with: "file:".utf8) { workingDirectory = parser.payload.text }
        case .notification:
            let payload = parser.payload.bytes
            if Self.isCommand(payload) {
                progress = Self.progress(payload, after: progress)
            } else if !payload.isEmpty {
                post(title: [], body: payload[...])
            }
        case .extensionCommand:
            if let (title, body) = Self.notification(parser.payload.bytes) { post(title: title, body: body) }
        case .hyperlink:
            switch Link.command(parser.payload.bytes) {
            case .open(let link): pen.link = screen.number(for: link, pen: pen)
            case .close: pen.link = 0
            case nil: break
            }
        case .pasteboard:
            if let text = Self.pasteboardText(parser.payload.bytes) { events.copiedText = text }
        case .pointerShape:
            // A CSS cursor name is a short run of lowercase letters and hyphens, so anything else, such as kitty's
            // push and pop or an image's `url()`, changes nothing.
            let name = parser.payload.bytes
            if name.count <= 32, name.allSatisfy({ $0 == 0x2d || 0x61...0x7a ~= $0 }),
               !name.elementsEqual(pointerShape.utf8) {
                pointerShape = parser.payload.text
                generation &+= 1
            }
        case .commandMark: markCommand(parser.payload.bytes)
        default:
            let before = programColors
            programColors.apply(function, payload: parser.payload.bytes, palette: palette, cursor: cursorColor,
                                reply: &reply)
            if programColors != before { generation &+= 1 }
        }
    }

    /// Reads the parser's payload, and only replies.
    private mutating func perform(_ function: ControlFunction.DCS, reply: inout [UInt8]) {
        switch function {
        case .requestStatusString: reply += pen.statusString(parser.payload.bytes).utf8
        case .requestCapabilities: Self.reportCapabilities(parser.payload.bytes, reply: &reply)
        }
    }

    /// Reads the parser's payload, which changes what a view shows when an image comes or goes.
    private mutating func perform(_ function: ControlFunction.APC, reply: inout [UInt8]) {
        switch function {
        case .graphics:
            let before = images.kept
            reply += images.perform(parser.payload.bytes, alternate: screen.isAlternate)
            if images.kept != before { generation &+= 1 }
        }
    }

    // The functions longer than a line, each written in the screen's five operations.

    /// The rows CUP and VPA count from. Origin mode counts from the top margin.
    private var originTop: Int { modes.origin ? screen.scrollRegion.lowerBound : 0 }

    /// Origin mode keeps the cursor's row within the scroll region.
    private func confined(_ row: Int) -> Int {
        guard modes.origin else { return row }
        return min(max(row, screen.scrollRegion.lowerBound), screen.scrollRegion.upperBound)
    }

    /// Places the cursor for the controls that address a row, counting rows from the origin.
    private mutating func position(row: Int, column: Int) {
        screen.move(toRow: confined(originTop + row), column: column)
    }

    /// Brings a cursor at the pending wrap back to the last column, as most functions that act at the cursor
    /// do first.
    private mutating func endPendingWrap() { screen.move(toRow: screen.row, column: screen.column) }

    // CUU and CUD stop at the scroll margin when they start inside the region, and at the screen's edge otherwise.
    private func row(above count: Int) -> Int {
        let top = screen.scrollRegion.lowerBound
        return max(screen.row >= top ? top : 0, screen.row - count)
    }

    private func row(below count: Int) -> Int {
        let bottom = screen.scrollRegion.upperBound
        return min(screen.row <= bottom ? bottom : size.rows - 1, screen.row + count)
    }

    /// IND moves down a row, or scrolls the region up at its bottom margin, and a region at the top of
    /// the screen sends its top row to history. Below the region, the cursor stops at the last row.
    private mutating func index() {
        let region = screen.scrollRegion
        if screen.row == region.upperBound {
            screen.scroll(region, up: 1, style: pen.eraseStyle, intoHistory: true)
        } else {
            screen.move(toRow: screen.row + 1)
        }
    }

    /// LF, VT and FF move down as IND does, and the row they move to starts a new line. At a pending wrap
    /// they first come back to the last column.
    private mutating func lineFeed() {
        if screen.column == size.columns { screen.move(toColumn: size.columns - 1) }
        let row = screen.row
        index()
        if screen.row != row { screen.startLine(at: screen.row) }
    }

    /// OSC 133 marks the parts of a shell's commands, by a letter and then options after semicolons.
    ///
    /// - A starts a prompt. It first starts a fresh line, so output without a final newline keeps its row, and the
    ///   prompt's row never continues the row above, as zsh's PROMPT_SP leaves it after such output. A prompt ends
    ///   any command still running without a status, so a shell that skips D after an interrupt leaves none running.
    /// - B ends the prompt where the command line starts, as ``commandLineStart`` says, unless a command runs or the
    ///   alternate screen shows.
    /// - C starts a command, and marks its output's first row unless the output starts on the prompt's row.
    /// - D ends the running command, and its exit status goes to the prompt of the nearest command at or above the
    ///   cursor, unless a reset forgot the prompt or that prompt has already ended, since then it's another command's.
    ///   A status that isn't a decimal number is none, which leaves the prompt without one. With no command running,
    ///   D only says the shell marks its commands.
    ///
    /// A's option redraw=1 says the shell draws its whole prompt again at a new width, as zsh does, so a resize keeps
    /// the prompt's rows for it, and click_events=1 says it moves its own cursor to a click on its command line, as
    /// fish does. Other letters do nothing, as do the other options integrations add. ED erasing the prompt's row
    /// moves it, as `eraseRows` says. Each command's start and end go to `events` once, so a second C or a stray D
    /// adds nothing.
    private mutating func markCommand(_ payload: [UInt8]) {
        var fields = Fields(payload[...])
        guard let letter = fields.next(), letter.count == 1 else { return }
        switch letter[0] {
        case UInt8(ascii: "A"):
            if screen.column != 0 {
                screen.move(toColumn: 0)
                index()
            }
            screen.startLine(at: screen.row)
            screen.mark(history.count + screen.row, as: .prompt(status: nil))
            if commandRunning { events.commands.append(.end(status: nil)) }
            commandRunning = false
            prompt = Prompt(options: fields)
            commandLine = nil
        case UInt8(ascii: "B"):
            guard !commandRunning, !screen.isAlternate else { return }
            commandLine = ((history.count + screen.row) &+ history.evictedRows, screen.column)
        case UInt8(ascii: "C"):
            commandLine = nil
            let row = history.count + screen.row
            if self.row(atAbsoluteIndex: row).mark?.isPrompt != true { screen.mark(row, as: .output) }
            if !commandRunning { events.commands.append(.start) }
            (commandRunning, marksCommands) = (true, true)
        case UInt8(ascii: "D"):
            marksCommands = true
            guard commandRunning else { return }
            let status = fields.next()?.number.map { Int32(clamping: $0) }
            if prompt != nil, let status, let row = command(from: history.count + screen.row, older: true),
               case .prompt(nil, let erased)? = self.row(atAbsoluteIndex: row).mark {
                screen.mark(row, as: .prompt(status: status, erased: erased))
            }
            events.commands.append(.end(status: status))
            (commandRunning, prompt) = (false, nil)
        default: return
        }
        generation &+= 1
    }

    // Backspace and tabs stay out of line, so the C0 switch stays small enough to inline into `write`,
    // where CR and LF need it.

    /// BS moves one column left, measuring from the last column at a pending wrap.
    @inline(never)
    private mutating func backspace() { screen.move(toColumn: min(screen.column, size.columns - 1) - 1) }

    /// HT, CHT and CBT move from stop to stop, and keep a pending wrap until the next print.
    @inline(never)
    private mutating func tab(_ count: Int, forward: Bool) {
        guard screen.column < size.columns else { return }
        for _ in 0..<min(count, size.columns) {
            screen.move(toColumn: forward ? screen.tabs.next(after: screen.column)
                                          : screen.tabs.previous(before: screen.column))
        }
    }

    /// REP prints the character left of the cursor again, with its combining marks, in the pen
    /// and without the character set. It prints at most 65,535 scalars, so a hostile count or cluster
    /// can't stall the reader.
    private mutating func repeatPrecedingCharacter(_ count: Int) {
        guard let scalars = precedingCharacter.map({ Array($0.cell.text.unicodeScalars) }), !scalars.isEmpty else {
            return
        }
        for _ in 0..<min(count, 65_535 / scalars.count) {
            for scalar in scalars {
                screen.print(scalar, width: ColumnWidth.of(scalar), pen: pen, wraparound: modes.wraparound,
                             insert: modes.insert)
            }
        }
    }

    /// The cell left of the cursor, or the wide character whose second half is there.
    private var precedingCharacter: (column: Int, cell: Cell)? {
        guard screen.column > 0 else { return nil }
        let row = screen[row: screen.row]
        let column = row.start(before: screen.column)
        return (column, row[column])
    }

    /// EL erases the cursor's row from or through the cursor, or all of it. A row erased to its end still continues
    /// the line above, since a shell crosses the margin by printing a space past it and erasing it from the next
    /// row's start, but the row below no longer continues it.
    private mutating func eraseLine(_ range: EraseRange) {
        let row = screen.row, column = screen.column
        switch range {
        case .toEnd:
            screen.erase(column..<size.columns, inRow: row, style: pen.eraseStyle)
            if row + 1 < size.rows { screen.startLine(at: row + 1) }
        case .toCursor:
            screen.erase(0..<(column + 1), inRow: row, style: pen.eraseStyle)
        case .entire:
            screen.erase(0..<size.columns, inRow: row, style: pen.eraseStyle)
            if row + 1 < size.rows { screen.startLine(at: row + 1) }
        }
    }

    /// ED erases the cursor's row as EL does and every row after or before it, or the whole screen. It empties the
    /// cursor's row too when it erases all of it, from the first column or through the last.
    private mutating func eraseDisplay(_ range: EraseRange) {
        let row = screen.row
        switch range {
        case .toEnd:
            let emptied = (screen.column == 0 ? row : row + 1)..<size.rows
            eraseLine(.toEnd)
            eraseRows((row + 1)..<size.rows, emptying: emptied)
        case .toCursor:
            let emptied = 0..<(screen.column + 1 >= size.columns ? row + 1 : row)
            eraseLine(.toCursor)
            screen.startLine(at: row)
            // An erased right margin ends the next row's continuation.
            if screen.column + 1 >= size.columns, row + 1 < size.rows { screen.startLine(at: row + 1) }
            eraseRows(0..<row, emptying: emptied)
        case .entire:
            eraseRows(0..<size.rows, emptying: 0..<size.rows)
        }
    }

    /// ED erases whole `rows` here, and leaves every row of `emptied` blank. Erasing the prompt the shell last started,
    /// the lowest on the screen, while the shell waits at it moves the prompt's mark to the cursor's row, since zsh
    /// and bash home the cursor and erase the screen for ⌃L, then draw the prompt again there. While its command runs,
    /// erasing where the command starts, its prompt or the row its output starts on, moves that start to the first row
    /// emptied, where the command prints next, as after `clear`. The prompt moves there erased, since its output then
    /// starts on its row. jest erases the screen before it homes the cursor, so the cursor's row isn't the place.
    /// The cursor's row counts as emptied only while a command runs, since zsh erases from the prompt it waits at
    /// whenever it draws that prompt again.
    private mutating func eraseRows(_ rows: Range<Int>, emptying emptied: Range<Int>) {
        let emptied = commandRunning ? emptied : rows
        guard prompt != nil, !emptied.isEmpty else {
            screen.erase(rows: rows, style: pen.eraseStyle)
            return
        }
        let lowest = lowestPrompt
        let erasesPrompt = lowest.map(emptied.contains) == true
        // Each output mark below the lowest prompt is the running command's.
        let erasesOutput = commandRunning && emptied.contains { $0 > (lowest ?? -1) && screen[row: $0].mark == .output }
        screen.erase(rows: rows, style: pen.eraseStyle)
        // EL keeps the cursor's row's mark, which goes when the row is emptied too.
        if emptied != rows { screen.mark(history.count + screen.row, as: nil) }
        if erasesPrompt && !commandRunning {
            screen.mark(history.count + screen.row, as: .prompt(status: nil))
        } else if erasesPrompt {
            screen.mark(history.count + emptied.lowerBound, as: .prompt(status: nil, erased: true))
        } else if erasesOutput {
            screen.mark(history.count + emptied.lowerBound, as: .output)
        }
    }

    /// ED 3 empties history. A command running with no prompt on the screen has its prompt in history or gone from
    /// it, so the command starts again on the screen's top row, erased as a prompt ED erases is, since `clear` erases
    /// history after the screen, where a long command's prompt has scrolled.
    private mutating func eraseHistory() {
        let erasesPrompt = commandRunning && prompt != nil && history.count > 0 && lowestPrompt == nil
        screen.eraseHistory()
        if erasesPrompt { screen.mark(0, as: .prompt(status: nil, erased: true)) }
    }

    /// The lowest row on the screen a prompt starts on.
    private var lowestPrompt: Int? { (0..<size.rows).last { screen[row: $0].mark?.isPrompt == true } }

    /// DECSC saves the position, the pen and the character set. It leaves out origin mode, since no
    /// workflow needs it saved. A restore keeps the open link, so the saved pen leaves it out.
    private mutating func saveCursor() {
        var saved = SavedCursor(row: screen.row, column: screen.column, pen: pen, characterSet: characterSets.active)
        saved.pen.link = 0
        screen.saved = saved
    }

    /// The link stays open across a restore, as it does across SGR 0, since it isn't a rendition.
    private mutating func restoreCursor() {
        let saved = screen.saved
        screen.move(toRow: confined(saved.row), column: saved.column)
        let link = pen.link
        pen = saved.pen
        pen.link = link
        characterSets.active = saved.characterSet
    }

    /// The kitty keyboard protocol's query answers with the active screen's flags, and its push, pop
    /// and set change them.
    private mutating func performKeyboard(_ function: ControlFunction.CSI, in chunk: Span<UInt8>, reply: inout [UInt8]) {
        switch function {
        case .queryKeyboardFlags: reply += "\u{1b}[?\(screen.keyboard.top.intersection(.applied).rawValue)u".utf8
        case .pushKeyboardFlags: screen.keyboard.push(KeyboardFlags(parameter: parser.parameters.value(0, in: chunk)))
        case .popKeyboardFlags: screen.keyboard.pop(parser.parameters.value(0, in: chunk, default: 1))
        default:
            screen.keyboard.update(KeyboardFlags(parameter: parser.parameters.value(0, in: chunk)),
                                   mode: parser.parameters.value(1, in: chunk, default: 1))
        }
    }

    /// DECSTR resets modes, margins, the pen, the character sets and the saved cursor, and empties both
    /// screens' keyboard flags. It keeps the screen, the cursor position, mouse reporting, appearance reports
    /// and the program's colors.
    private mutating func softReset() {
        let kept = (tracking: modes.mouseTracking, sgr: modes.mouseSGR, appearance: modes.reportAppearance)
        resetModes()
        pen = Style()
        characterSets = CharacterSets()
        modes.mouseTracking = kept.tracking
        modes.mouseSGR = kept.sgr
        modes.reportAppearance = kept.appearance
        screen.scrollRegion = 0...(size.rows - 1)
        screen.saved = SavedCursor()
        screen.emptyKeyboards()
    }

    /// RIS also resets mouse reporting and starts both screens over, without history or images. It keeps the title,
    /// the working directory and the colors, including those the program set, which are all still true. It ends the
    /// progress, since a program that resets has stopped the task, and one still working sends it again, and gives the
    /// view back its pointer. A command still running runs on, and since the reset erased its prompt, its end marks
    /// none.
    private mutating func fullReset() {
        resetModes()
        pen = Style()
        characterSets = CharacterSets()
        screen.reset()
        images = Images()
        progress = nil
        pointerShape = ""
        prompt = nil
        commandLine = nil
    }

    /// Shows the alternate buffer or the normal one. The alternate buffer's images go with its cells.
    private mutating func setAlternate(_ enabled: Bool) {
        if !enabled, screen.isAlternate { images.leaveAlternate() }
        screen.setAlternate(enabled, pen: pen)
    }

    /// Both resets return the modes to their defaults, except LNM and the blink that DECSET 12 chose, which survive.
    private mutating func resetModes() {
        var reset = Modes()
        reset.cursorBlink = modes.cursorBlink
        reset.newLine = modes.newLine
        modes = reset
    }

    private mutating func setModes(enabled: Bool, in chunk: Span<UInt8>) {
        for index in 0..<parser.parameters.count(in: chunk) {
            switch Mode(rawValue: parser.parameters.value(index, in: chunk)) {
            case .insert: modes.insert = enabled
            case .newLine: modes.newLine = enabled
            case nil: break
            }
        }
    }

    private func modeState(_ mode: Int) -> ModeState {
        switch Mode(rawValue: mode) {
        case .insert: ModeState(modes.insert)
        case .newLine: ModeState(modes.newLine)
        // The keyboard never locks (KAM, 2) and local echo stays off (SRM, 12).
        case nil: mode == 2 ? .permanentlyReset : mode == 12 ? .permanentlySet : .unrecognized
        }
    }

    private func privateModeState(_ mode: Int) -> ModeState {
        guard let mode = PrivateMode(rawValue: mode) else {
            return switch mode {
            // X10 mouse reports and pixel mouse coordinates stay off.
            case 9, 1016: .reset
            // Keys always autorepeat (DECARM, 8), and emoji sequences always print as one character (2027).
            // Backspace sends DEL, and the UTF-8 and urxvt mouse encodings are unsupported.
            case 8, 2027: .permanentlySet
            case 67, 1005, 1015: .permanentlyReset
            default: .unrecognized
            }
        }
        return switch mode {
        case .applicationCursorKeys: ModeState(modes.applicationCursorKeys)
        case .ansi: .unrecognized
        case .origin: ModeState(modes.origin)
        case .wraparound: ModeState(modes.wraparound)
        case .cursorBlink: ModeState(modes.cursorBlink)
        case .cursorVisible: ModeState(modes.cursorVisible)
        case .applicationKeypad: ModeState(modes.applicationKeypad)
        case .mousePress: ModeState(modes.mouseTracking == .press)
        case .mouseDrag: ModeState(modes.mouseTracking == .drag)
        case .mouseMotion: ModeState(modes.mouseTracking == .all)
        case .sendFocus: ModeState(modes.sendFocus)
        case .mouseSGR: ModeState(modes.mouseSGR)
        // 1048 saves and restores the cursor rather than holding a state, so it reports as set.
        case .saveCursor: .set
        case .alternateScreenOnly, .alternateScreenClearing, .alternateScreen: ModeState(screen.isAlternate)
        case .bracketedPaste: ModeState(modes.bracketedPaste)
        case .synchronizedOutput: ModeState(modes.synchronizedOutput)
        case .reportAppearance: ModeState(modes.reportAppearance)
        }
    }

    private mutating func setPrivateModes(enabled: Bool, in chunk: Span<UInt8>, reply: inout [UInt8]) {
        for index in 0..<parser.parameters.count(in: chunk) {
            guard let mode = PrivateMode(rawValue: parser.parameters.value(index, in: chunk)) else { continue }
            setPrivateMode(mode, enabled: enabled)
            // Setting focus reporting, even again, reports the current focus.
            if mode == .sendFocus && enabled { reply += encode(.focus(isFocused)) }
        }
    }

    /// DECSCUSR 0 returns the cursor to the view's shape and the default blink.
    private mutating func setCursorStyle(_ parameter: Int) {
        guard parameter != 0 else {
            (modes.cursorShape, modes.cursorBlinkOverride) = (nil, nil)
            return
        }
        // An unknown style keeps the shape, and like the others uses an odd value for blinking and an even value for
        // steady.
        if let shape = CursorShape(style: parameter) { modes.cursorShape = shape }
        modes.cursorBlinkOverride = !parameter.isMultiple(of: 2)
    }

    private mutating func setMouseTracking(_ tracking: MouseTracking) {
        guard modes.mouseTracking != tracking else { return }
        modes.mouseTracking = tracking
        generation &+= 1
    }

    private mutating func setPrivateMode(_ mode: PrivateMode, enabled: Bool) {
        switch mode {
        case .applicationCursorKeys: modes.applicationCursorKeys = enabled
        case .ansi:
            guard enabled else { return }
            for slot in 0..<4 { characterSets.designate(.ascii, slot: slot) }
        case .origin:
            modes.origin = enabled
            position(row: 0, column: 0)
            generation &+= 1
        case .wraparound: modes.wraparound = enabled
        case .cursorBlink:
            modes.cursorBlink = enabled
            generation &+= 1
        case .cursorVisible:
            modes.cursorVisible = enabled
            generation &+= 1
        case .applicationKeypad: modes.applicationKeypad = enabled
        case .mousePress, .mouseDrag, .mouseMotion:
            let tracking: MouseTracking = switch (enabled, mode) {
            case (true, .mousePress): .press
            case (true, .mouseDrag): .drag
            case (true, .mouseMotion): .all
            default: .off
            }
            setMouseTracking(tracking)
        case .mouseSGR: modes.mouseSGR = enabled
        case .sendFocus: modes.sendFocus = enabled
        case .saveCursor:
            if enabled { saveCursor() } else { restoreCursor() }
            generation &+= 1
        case .alternateScreen:
            // Leaving restores the normal screen's saved cursor even when the alternate screen wasn't active.
            if enabled { saveCursor() }
            setAlternate(enabled)
            if !enabled { restoreCursor() }
            generation &+= 1
        case .alternateScreenOnly, .alternateScreenClearing:
            // Each screen keeps its own region, and origin mode moves the cursor into the new one,
            // keeping a pending wrap.
            setAlternate(enabled)
            screen.move(toRow: confined(screen.row))
            generation &+= 1
        case .bracketedPaste: modes.bracketedPaste = enabled
        case .synchronizedOutput:
            // The presenter owns the timeout. Parsing, input and replies continue during a batch.
            generation &+= 1
            modes.synchronizedOutputID = enabled ? generation : nil
        // Setting it sends nothing. A program asks with DECDSR 996 for the current appearance.
        case .reportAppearance: modes.reportAppearance = enabled
        }
    }
}
