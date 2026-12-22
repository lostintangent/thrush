import ThrushCore

/// A full screen drawn as a renderer asks for it. Cold, every row builds its quads and every glyph takes a number,
/// as after a resize or a new font. Warm, nothing changed, as when the cursor blinks, so the frame only lists the
/// rows a renderer kept. The styled screen and the shell output draw their rows as they are. The linked log draws
/// through a viewport, which first finds the URLs in its plain text to mark them, as a touch screen does. For a
/// pointer, as on a Mac, it draws with its links unmarked, so they show nothing until one is engaged. Resized ahead,
/// a canvas a column narrower draws the log with 10,000 rows of history before the program answers, so its cold frame
/// first resizes a copy, and it must fit one 120 Hz frame.
struct DrawingTiming: Encodable {
    let screen: String
    let grid: BenchmarkGrid
    let quads: Int
    let glyphs: Int
    /// The URLs the viewport found in the screen's plain text.
    let foundLinks: Int
    let cold: Timing
    let warm: Timing

    static func measure() throws -> [DrawingTiming] {
        let grid = BenchmarkGrid.window, metrics = GridMetrics.window

        // Every row ends in a box character, so a canvas that cut the last column would leave it out.
        let right = metrics.x(grid.columns)
        let styled = try measure("Styled screen", styledScreen(grid)) { frame in
            guard frame.rows.allSatisfy({
                $0.quads?.contains { $0.material == Material.glyph && $0.x + $0.width == right } == true
            }) else { throw BenchmarkError("The styled \(grid) drawing must reach its last column on every row.") }
        }
        let shell = try measure("Shell output", shellOutput(grid))

        let (log, urls) = linkedLog(grid)
        let logs = try [("Linked log", true), ("Linked log for a pointer", false)].map { screen, marksLinks in
            let drawing = try measure(screen, grid, links: { $0.foundLinks.count },
                                      { Viewport(showing: log.snapshot()) }) {
                $0.draw(marksLinks: marksLinks)
            }
            guard drawing.foundLinks == urls else {
                throw BenchmarkError("The \(screen) at \(grid) must find its \(urls) URLs, not \(drawing.foundLinks).")
            }
            return drawing
        }

        // The canvas narrows by a column and draws before the program answers, from a copy of the long log resized
        // ahead of the answer within the frame.
        let long = longLinkedLog(grid), narrower = BenchmarkGrid(columns: grid.columns - 1, rows: grid.rows)
        let (width, height) = metrics.canvas(for: narrower.size)
        let ahead = try measure("Resized ahead", narrower, links: { $0.foundLinks.count },
                                { Viewport(showing: long.snapshot()) }) {
            if !$0.isResizedAhead { $0.resizeAhead(to: narrower.size) }
            return $0.frame(width: width, height: height, theme: .dark)!
        }
        try ahead.cold.checkFitsAFrame("A frame resized ahead of the answer")

        // The marked session's latest screen, where failed commands draw their part of the command bar, beside the
        // same text from a shell that doesn't mark it, in the Mac's padding, where the bar fits.
        let sessions = try [true, false].map { marked in
            var session = Terminal(size: grid.size)
            _ = session.write(CommandTiming.markedSession(marked: marked))
            return try measure(marked ? "Marked commands" : "Unmarked commands", session, metrics: .macWindow) { frame in
                let draws = frame.rows.contains { $0.quads?.contains { $0.material == Material.capsule } == true }
                guard draws == marked else {
                    throw BenchmarkError("Only the marked session at \(grid) must draw a failed command's bar.")
                }
            }
        }

        // Toy's conversation lists its five images, each with its PNG, since the renderer has none yet.
        let conversation = try measure("Avatars and a picture", ImageUpload.conversation(grid)) { frame in
            guard frame.images.count == 5, frame.images.allSatisfy({ $0.png != nil }) else {
                throw BenchmarkError("The conversation at \(grid) must list its five images with their PNGs.")
            }
        }
        return [styled, shell] + logs + [ahead] + sessions + [conversation]
    }

    /// Draws a terminal's own rows.
    private static func measure(_ screen: String, _ terminal: Terminal, metrics: GridMetrics = .window,
                                check: (Viewport.Frame) throws -> Void = { _ in }) throws -> DrawingTiming {
        let rows = terminal.rows, (width, height) = metrics.canvas(for: terminal.size)
        return try measure(screen, BenchmarkGrid(terminal.size), check: check, { RowBuilder() }) {
            $0.frame(rows, of: terminal, cursorRow: terminal.cursorRow, width: width, height: height, metrics: metrics,
                     theme: .dark)
        }
    }

    /// Draws `screen` cold with a new drawer each pass, then warm with the same one.
    private static func measure<Drawer>(_ screen: String, _ grid: BenchmarkGrid, links: (inout Drawer) -> Int = { _ in 0 },
                                        check: (Viewport.Frame) throws -> Void = { _ in }, _ drawer: () -> Drawer,
                                        draw: (inout Drawer) -> Viewport.Frame) throws -> DrawingTiming {
        var first = drawer()
        let frame = draw(&first)
        try check(frame)
        let passes = try (0..<28).map { _ in
            var drawer = drawer(), cold = Pass(), warm = Pass()
            let built = cold.measure { draw(&drawer) }, kept = warm.time { draw(&drawer) }
            guard built.rowsBuilt == grid.rows, built.rows.count == grid.rows, built.glyphs == frame.glyphs,
                  kept.rowsBuilt == 0, kept.rows.count == grid.rows else {
                throw BenchmarkError("The \(screen) at \(grid) must build every row once and then none.")
            }
            return (cold: cold, warm: warm)
        }.dropFirst(3)
        let quads = frame.rows.reduce(0) { $0 + ($1.quads?.count ?? 0) } + (frame.cursor?.quads.count ?? 0)
        return DrawingTiming(screen: screen, grid: grid, quads: quads, glyphs: frame.glyphs.count,
                             foundLinks: links(&first), cold: Timing(passes.map(\.cold)), warm: Timing(passes.map(\.warm)))
    }

    /// A build log whose lines each wrap once and name the runs, pull requests and docs they come from as plain
    /// URLs, one of them across the wrap. With `fullHistory`, blank lines fill history first. Returns the terminal and
    /// how many URLs it printed.
    static func linkedLog(_ grid: BenchmarkGrid, fullHistory: Bool = false) -> (Terminal, urls: Int) {
        var terminal = Terminal(size: grid.size)
        if fullHistory { _ = terminal.write(Array(String(repeating: "\r\n", count: 1_000 + grid.rows).utf8)) }
        let (lines, urls) = logLines(grid)
        let output = lines.enumerated().map { "\u{1b}[\(2 * $0.offset + 1);1H" + $0.element }.joined()
        _ = terminal.write(Array(output.utf8))
        return (terminal, urls)
    }

    /// The linked log's lines printed one after another until they fill the most history a terminal keeps, as a
    /// long build leaves it, with the last of them on the screen.
    private static func longLinkedLog(_ grid: BenchmarkGrid) -> Terminal {
        let most = Terminal.historyLimits.upperBound
        var terminal = Terminal(size: grid.size, historyLimit: most)
        let lines = logLines(grid).0
        let screens = (most + grid.rows) / grid.rows + 1
        _ = terminal.write(Array(Array(repeating: lines.joined(separator: "\r\n"), count: screens)
            .joined(separator: "\r\n").utf8))
        return terminal
    }

    /// A screen's worth of the linked log's lines, each two rows long, and how many URLs they name.
    private static func logLines(_ grid: BenchmarkGrid) -> ([String], urls: Int) {
        var lines: [String] = [], urls = 0
        for line in 0..<(grid.rows / 2) {
            let words = [
                "PASS", "Tests/ThrushCoreTests/DrawingTests.swift", "(\(line + 3) ms)", "log",
                "https://ci.thrush.dev/runs/\(47_098_659 + line)/jobs/\(line % 7)", "review",
                "https://github.com/lostintangent/thrush/pull/\(400 + line)#discussion_r\(1_000 + line)",
                "and", "https://thrush.dev/docs/rendering#row-buffers", "warning: unused value", "from",
                "http://localhost:8080/session/\(line)?attach=1", "via",
                "https://example.com/releases/\(line)/notes.html", "ok",
            ]
            var text = ""
            for word in words where text.count + word.count + 1 <= 2 * grid.columns - 2 {
                text += (text.isEmpty ? "" : " ") + word
                if word.hasPrefix("http") { urls += 1 }
            }
            lines.append(text)
        }
        return (lines, urls)
    }

    /// A command's output in short lines that end far from the right edge, each with a colored count, a wide
    /// character and an accent written as a combining mark.
    private static func shellOutput(_ grid: BenchmarkGrid) -> Terminal {
        var terminal = Terminal(size: grid.size)
        let lines = (0..<grid.rows).map {
            "\u{1b}[32m\(1_000 + $0)\u{1b}[0m compile Sources/cafe\u{301}/界/unit-\($0).swift"
        }
        _ = terminal.write(Array(lines.joined(separator: "\r\n").utf8))
        return terminal
    }

    /// Source code, listings and links in every style a program sets: 16, 256 and direct colors, bold and
    /// italic faces, each underline, inverse and faint text, wide glyphs, emoji and box drawing, with a rule down
    /// the last column.
    private static func styledScreen(_ grid: BenchmarkGrid) -> Terminal {
        let styles = ["1;34", "32", "38;5;208", "38;2;180;120;255;48;2;30;30;40", "4;33", "4:3;58:5:196", "7", "2;3",
                      "9;31", "53;36", "1;3;35", "4:4", "44;97", "4:2;91", "4:5;38;5;45", "0"]
        let words = ["let", "drawing", "=", "rows.draw(snapshot,", "width:", "1024)", "翼漢字", "─┼─╮", "😀",
                     "// the viewport", "\u{1b}]8;;https://thrush.dev/x\u{1b}\\thrush.dev\u{1b}]8;;\u{1b}\\", "Résumé",
                     "▄▀█░", "func", "{", "}", "[42]", "->", "nil", "return"]
        var terminal = Terminal(size: grid.size)
        // Without autowrap, each row's overflow stays in its last column and the screen never scrolls.
        var output = "\u{1b}[?7l"
        for row in 0..<grid.rows {
            output += "\u{1b}[\(row + 1);1H"
            for index in 0..<48 {
                let pick = row * 7 + index * 3
                output += "\u{1b}[0;\(styles[pick % styles.count])m\(words[pick % words.count])\u{1b}[0m "
            }
            output += "\u{1b}[\(row + 1);\(grid.columns)H\u{1b}[1;34m│\u{1b}[0m"
        }
        _ = terminal.write(Array(output.utf8))
        return terminal
    }
}
