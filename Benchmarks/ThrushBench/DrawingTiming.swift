import Dispatch
import ThrushCore

/// A full screen drawn as a renderer asks for it. Cold, every row builds its quads and every glyph takes a number,
/// as after a resize or a new font. Warm, nothing changed, as when the cursor blinks, so the frame only lists the
/// rows a renderer kept. The styled screen and the shell output draw their rows as they are. The linked log draws
/// through a viewport, which first finds the URLs in its plain text to mark them, as a touch screen does. For a
/// pointer, as on a Mac, it draws with its links unmarked, so they show nothing until one is engaged. Resized ahead,
/// a canvas a column narrower draws the log with 10,000 rows of history before the program answers, so its cold frame
/// first resizes a copy, and it must fit one 120 Hz frame. The report also gives the fewest instructions a cold frame
/// retired.
struct DrawingTiming: Encodable {
    let screen: String
    let grid: BenchmarkGrid
    let quads: Int
    let glyphs: Int
    /// The URLs the viewport found in the screen's plain text.
    let foundLinks: Int
    let measuredPasses: Int
    let cold: Timing
    /// Absent where the processor doesn't count instructions for the process.
    let coldInstructions: UInt64?
    let warm: Timing

    /// A wide desktop window at 2× scale.
    static let grid = BenchmarkGrid(columns: 200, rows: 60)
    static let metrics = GridMetrics(scale: 2, pointSize: 13, lineHeight: 1.3, padding: (4, 6, 4, 6),
                                     advance: 7.83, ascent: 12.4, xHeight: 6.8, ascender: 9.6)

    static func measure() throws -> [DrawingTiming] {
        let (width, height) = metrics.canvas(for: grid.size)

        let styled = styledScreen(grid), styledRows = styled.rows
        let styledDrawing = try measure("Styled screen", grid) {
            var builder = RowBuilder()
            return {
                let frame = builder.frame(styledRows, of: styled, cursorRow: styled.cursorRow, width: width,
                                          height: height, metrics: metrics, theme: .dark)
                return frame
            }
        }
        // Every row ends in a box character, so a canvas that cut the last column would leave it out.
        let right = metrics.x(grid.columns)
        guard styledDrawing.first.rows.allSatisfy({
            $0.quads?.contains { $0.material == Material.glyph && $0.x + $0.width == right } == true
        }) else { throw BenchmarkError("The styled \(grid) drawing must reach its last column on every row.") }

        let shell = shellOutput(grid), shellRows = shell.rows
        let shellDrawing = try measure("Shell output", grid) {
            var builder = RowBuilder()
            return {
                let frame = builder.frame(shellRows, of: shell, cursorRow: shell.cursorRow, width: width,
                                          height: height, metrics: metrics, theme: .dark)
                return frame
            }
        }

        let (log, urls) = linkedLog(grid)
        var logDrawings: [DrawingTiming] = []
        for (screen, marksLinks) in [("Linked log", true), ("Linked log for a pointer", false)] {
            var viewport = Viewport()
            let drawing = try measure(screen, grid, links: { viewport.foundLinks.count }) {
                viewport = Viewport()
                viewport.layout(height: height, metrics: metrics, inset: 0)
                viewport.display(log.snapshot())
                return { viewport.frame(width: width, height: height, theme: .dark, marksLinks: marksLinks)! }
            }
            guard drawing.timing.foundLinks == urls else {
                throw BenchmarkError("The \(screen) at \(grid) must find its \(urls) URLs, "
                                     + "not \(drawing.timing.foundLinks).")
            }
            logDrawings.append(drawing.timing)
        }

        // The canvas narrows by a column and draws before the program answers, from a copy of the long log resized
        // ahead of the answer within the frame.
        let (long, _) = longLinkedLog(grid)
        let narrower = BenchmarkGrid(columns: grid.columns - 1, rows: grid.rows)
        let narrowerWidth = metrics.canvas(for: narrower.size).width
        var aheadViewport = Viewport()
        let aheadDrawing = try measure("Resized ahead", narrower, links: { aheadViewport.foundLinks.count }) {
            aheadViewport = Viewport()
            aheadViewport.layout(height: height, metrics: metrics, inset: 0)
            aheadViewport.display(long.snapshot())
            var resized = false
            return {
                if !resized { aheadViewport.resizeAhead(to: narrower.size) }
                resized = true
                return aheadViewport.frame(width: narrowerWidth, height: height, theme: .dark)!
            }
        }
        let frame = HeadlessRecording.displayIntervalNanoseconds
        guard aheadDrawing.timing.cold.p95Nanoseconds <= frame else {
            let p95 = Double(aheadDrawing.timing.cold.p95Nanoseconds) / 1e6
            throw BenchmarkError("A frame resized ahead of the answer took \(p95) ms at p95, over one 120 Hz frame of 8.333 ms.")
        }

        // The marked session's latest screen, where failed commands draw their part of the command bar, beside the
        // same text from a shell that doesn't mark it, in the Mac's padding, where the bar fits.
        let padded = GridMetrics(scale: 2, pointSize: 13, lineHeight: 1.3, padding: (4, 6, 4, 12), advance: 7.83,
                                 ascent: 12.4, xHeight: 6.8, ascender: 9.6)
        let paddedWidth = padded.canvas(for: grid.size).width
        var sessions: [DrawingTiming] = []
        for marked in [true, false] {
            var session = Terminal(size: grid.size)
            _ = session.write(CommandTiming.markedSession(marked: marked))
            let rows = session.rows
            let drawing = try measure(marked ? "Marked commands" : "Unmarked commands", grid) {
                var builder = RowBuilder()
                return {
                    let frame = builder.frame(rows, of: session, cursorRow: session.cursorRow, width: paddedWidth,
                                              height: height, metrics: padded, theme: .dark)
                    return frame
                }
            }
            let bars = drawing.first.rows.filter { $0.quads?.contains { $0.material == Material.capsule } == true }
            guard bars.isEmpty != marked else {
                throw BenchmarkError("The \(marked ? "" : "un")marked session at \(grid) must draw a failed command's bar \(marked ? "" : "nowhere").")
            }
            sessions.append(drawing.timing)
        }

        // Toy's conversation lists its five images, each with its PNG, since the renderer has none yet.
        let conversation = ImageUpload.conversation(grid), conversationRows = conversation.rows
        let imageDrawing = try measure("Avatars and a picture", grid) {
            var builder = RowBuilder()
            return {
                let frame = builder.frame(conversationRows, of: conversation, cursorRow: conversation.cursorRow,
                                          width: width, height: height, metrics: metrics, theme: .dark)
                return frame
            }
        }
        guard imageDrawing.first.images.count == 5, imageDrawing.first.images.allSatisfy({ $0.png != nil }) else {
            throw BenchmarkError("The conversation at \(grid) must list its five images with their PNGs.")
        }
        return [styledDrawing.timing, shellDrawing.timing] + logDrawings + [aheadDrawing.timing] + sessions
            + [imageDrawing.timing]
    }

    /// Draws `screen` cold with a drawer `fresh` makes for each pass, then warm with the same drawer. `links` counts
    /// the URLs found after the first frame, outside the timing.
    private static func measure(_ screen: String, _ grid: BenchmarkGrid, links: () -> Int = { 0 },
                                fresh: () -> () -> Viewport.Frame)
        throws -> (timing: DrawingTiming, first: Viewport.Frame) {
        let draw = fresh()
        let first = draw()
        let found = links()
        let quads = first.rows.reduce(0) { $0 + ($1.quads?.count ?? 0) } + (first.cursor?.quads.count ?? 0)
        guard first.rowsBuilt == grid.rows, first.rows.count == grid.rows, draw().rowsBuilt == 0 else {
            throw BenchmarkError("The \(screen) at \(grid) must build every row once and then none.")
        }

        let warmups = 3, measured = 25
        var cold: [UInt64] = [], warm: [UInt64] = []
        var fewest = UInt64.max
        for pass in 0..<(warmups + measured) {
            let draw = fresh()
            let before = instructionsRetired()
            var start = DispatchTime.now().uptimeNanoseconds
            let built = draw()
            let coldTime = DispatchTime.now().uptimeNanoseconds - start
            if pass >= warmups, let before, let after = instructionsRetired() { fewest = min(fewest, after - before) }
            start = DispatchTime.now().uptimeNanoseconds
            let kept = draw()
            let warmTime = DispatchTime.now().uptimeNanoseconds - start
            guard built.rowsBuilt == grid.rows, built.glyphs == first.glyphs, kept.rowsBuilt == 0,
                  kept.rows.count == grid.rows else {
                throw BenchmarkError("The \(screen) at \(grid) drew differently between passes.")
            }
            if pass >= warmups {
                cold.append(coldTime)
                warm.append(warmTime)
            }
        }
        let timing = DrawingTiming(screen: screen, grid: grid, quads: quads, glyphs: first.glyphs.count,
                                   foundLinks: found, measuredPasses: measured, cold: Timing(cold),
                                   coldInstructions: fewest == .max ? nil : fewest, warm: Timing(warm))
        return (timing, first)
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
    /// long build leaves it, with the last of them on the screen. Returns the terminal and the URLs on its screen.
    static func longLinkedLog(_ grid: BenchmarkGrid) -> (Terminal, urls: Int) {
        let most = Terminal.historyLimits.upperBound
        var terminal = Terminal(size: grid.size, historyLimit: most)
        let (lines, urls) = logLines(grid)
        let screens = (most + grid.rows) / grid.rows + 1
        _ = terminal.write(Array(Array(repeating: lines.joined(separator: "\r\n"), count: screens)
            .joined(separator: "\r\n").utf8))
        return (terminal, urls)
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
