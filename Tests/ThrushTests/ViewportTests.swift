import Foundation
import Testing
import ThrushCore
@testable import Thrush

@Test func copyIncludesWholeGlyphsAndJoinsOnlySoftWraps() {
    var terminal = Terminal(size: .init(columns: 5, rows: 5))
    _ = terminal.write("abcd翼🐦e\u{301}Z\r\nnext  ".utf8)
    var viewport = Viewport()
    viewport.display(terminal.snapshot())
    #expect(viewport.text(in: .init(anchorRow: 1, anchorColumn: 1, headRow: 1, headColumn: 2)) == "翼🐦")
    #expect(viewport.text(in: .init(anchorRow: 4, anchorColumn: 0, headRow: 0, headColumn: 0))
            == "abcd翼🐦e\u{301}Z\nnext  ")
    viewport.selectLine(row: 1)
    #expect(viewport.selection.map { viewport.text(in: $0) } == "abcd翼🐦e\u{301}Z")
    viewport.selectWord(row: 1, column: 0)
    #expect(viewport.selection.map { viewport.text(in: $0) } == "abcd翼🐦e\u{301}Z")
}

@Test func scrollingAndSelectionStayOnTheSameRowsThroughRingEviction() {
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    for i in 0..<1_100 { _ = terminal.write("row \(i)\r\n".utf8) }
    var viewport = Viewport()
    viewport.display(terminal.snapshot())
    viewport.scroll(by: -5)
    viewport.selectLine(row: 1)
    let firstLine = viewport.text(in: .init(anchorRow: 0, anchorColumn: 0, headRow: 0, headColumn: 19))
    let selectedLine = viewport.selection.map { viewport.text(in: $0) }
    #expect(firstLine == "row 1092")
    #expect(selectedLine == "row 1093")
    for i in 1_100..<1_112 { _ = terminal.write("row \(i)\r\n".utf8) }
    viewport.display(terminal.snapshot())
    #expect(viewport.offset == 17)
    #expect(viewport.source?.viewport(rowsFromBottom: viewport.offset).rows[0].text == firstLine)
    #expect(viewport.selection.map { viewport.text(in: $0) } == selectedLine)
    viewport.scroll(by: viewport.offset)
    #expect(viewport.selection.map { viewport.text(in: $0) } == selectedLine)
    _ = terminal.write("\u{1b}[?1049h".utf8)
    viewport.display(terminal.snapshot())
    #expect(viewport.selection == nil)
    #expect(viewport.historyCount == 0)
}

@Test func reflowPreservesReaderAndCopyAcrossTheNewWraps() {
    var terminal = Terminal(size: .init(columns: 18, rows: 4))
    _ = terminal.write("build log\r\n0128  units/café/界/long-source-path\r\nok\r\nnext\r\ndone\r\n$ ".utf8)
    var viewport = Viewport()
    viewport.display(terminal.snapshot())
    viewport.scroll(by: -(viewport.historyCount - 1))
    viewport.selectLine(row: 1)
    let selected = viewport.selection.map { viewport.text(in: $0) }
    #expect(selected == "0128  units/café/界/long-source-path")
    terminal.resize(to: .init(columns: 11, rows: 4))
    viewport.display(terminal.snapshot())
    #expect(viewport.source?.viewport(rowsFromBottom: viewport.offset).rows[0].text == "0128  units")
    #expect(viewport.selection.map { viewport.text(in: $0) } == selected)
}

@MainActor @Test func hitTestingFollowsTheDrawnOffset() throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 720, height: 454))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    #if os(macOS)
    view.layout()
    #else
    view.layoutSubviews()
    #endif
    let grid = try #require(view.gridSize)
    let scale = try #require(view.metrics?.scale)
    var terminal = Terminal(size: grid)
    for i in 0..<grid.rows * 2 { _ = terminal.write("row \(i)\r\n".utf8) }
    view.display(terminal)
    let rest = view.cellRect(row: 2, column: 3)
    view.updateViewport { _ = $0.scroll(by: 7 - $0.rowHeight) }
    #expect(view.drawnOffset == 7)
    #expect(view.cellRect(row: 2, column: 3) == rest.offsetBy(dx: 0, dy: -7 / scale))
    for row in 1..<grid.rows {
        let rect = view.cellRect(row: row, column: 3)
        #expect(view.cell(at: .init(x: rect.midX, y: rect.minY + 0.01))?.row == row)
        #expect(view.cell(at: .init(x: rect.midX, y: rect.maxY - 0.01))?.row == row)
        #expect(view.cell(at: .init(x: rect.midX, y: rect.minY - 0.01))?.row == row - 1)
    }
}

@MainActor @Test func geometryUsesEachSnappedEdgeAndReportsEachSizeOnce() {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 720, height: 454))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    var sizes: [Terminal.Size] = []
    view.onGridSizeChange = { sizes.append($0) }
    #if os(macOS)
    view.layout()
    view.layout()
    #else
    view.layoutSubviews()
    view.layoutSubviews()
    #endif
    guard let grid = view.gridSize else { Issue.record("No native grid after layout."); return }
    view.display(Terminal(size: grid))
    for i in 0..<grid.columns {
        let rect = view.cellRect(row: 1, column: i)
        #expect(view.cell(at: .init(x: rect.minX, y: rect.midY))?.column == i)
        #expect(view.cell(at: .init(x: rect.maxX - 0.01, y: rect.midY))?.column == i)
    }
    view.frame.size.width -= 32
    #if os(macOS)
    view.layout()
    view.layout()
    #else
    view.layoutSubviews()
    view.layoutSubviews()
    #endif
    #expect(sizes.count >= 1)
    #expect(zip(sizes, sizes.dropFirst()).allSatisfy { $0 != $1 })
}

@MainActor @Test func pointerTrackingAndLocalOverrideFollowTheDisplayedModes() {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 360, height: 200))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    var terminal = Terminal(size: .init(columns: 30, rows: 10))
    var sent: [[UInt8]] = []
    view.onInput = { sent.append(terminal.encode($0)) }
    view.display(terminal)
    #expect(!view.reportPointer(.press, button: .left, row: 2, column: 3))
    _ = terminal.write("\u{1b}[?1000;1002;1003;1006h".utf8)
    view.display(terminal)
    #expect(view.reportPointer(.move, button: .none, row: 2, column: 3))
    #expect(view.reportPointer(.move, button: .none, row: 2, column: 3))
    #expect(!view.reportPointer(.press, button: .left, row: 2, column: 3, modifiers: .shift))
    #expect(view.reportPointer(.press, button: .left, row: 1, column: 4))
    #expect(sent == [Array("\u{1b}[<35;4;3M".utf8), Array("\u{1b}[<0;5;2M".utf8)])
}

private func replayScreen(_ lines: [String], columns: Int = 12, rows: Int = 3) -> Terminal.Snapshot {
    var terminal = Terminal(size: .init(columns: columns, rows: rows))
    _ = terminal.write(lines.joined(separator: "\r\n").utf8)
    return terminal.snapshot()
}

@Test func replacingReplayRelocatesWrappedReaderAndBackwardSelection() {
    var reader = Viewport()
    reader.display(replayScreen(["old", "0123456789abcdef", "after", "tail", "extra", "$"], columns: 8))
    reader.scroll(by: -(reader.historyCount - 2))
    reader.selection = .init(anchorRow: 0, anchorColumn: 3, headRow: 0, headColumn: 0)
    #expect(reader.selection.map { reader.text(in: $0) } == "89ab")

    reader.replace(replayScreen(["new", "old", "0123456789abcdef", "after", "tail", "extra", "$"], columns: 4))
    #expect(reader.source?.viewport(rowsFromBottom: reader.offset).rows.first?.text == "89ab")
    #expect(reader.selection == .init(anchorRow: 0, anchorColumn: 3, headRow: 0, headColumn: 0))
    #expect(reader.selection.map { reader.text(in: $0) } == "89ab")
}

@Test func replacingReplayFindsNearestSurvivingNeighborOrOldestRow() {
    var reader = Viewport()
    reader.display(replayScreen(["apple", "birch", "cedar", "elm", "fern", "ivy"]))
    reader.scroll(by: -(reader.historyCount - 2))
    reader.selectLine(row: 0)
    reader.replace(replayScreen(["first", "elm", "spruce", "birch", "end"]))
    #expect(reader.source?.viewport(rowsFromBottom: reader.offset).rows.first?.text == "elm")
    #expect(reader.selection == nil)

    reader.replace(replayScreen(["from scratch", "row two", "three", "four", "five"]))
    #expect(reader.offset == reader.historyCount)
    #expect(reader.source?.viewport(rowsFromBottom: reader.offset).rows.first?.text == "from scratch")
}

@Test func replacingReplayUsesUniqueNeighborsAndRejectsAmbiguousEndpoints() {
    var reader = Viewport()
    reader.display(replayScreen(["one", "repeat", "two", "tag", "repeat", "end", "live"]))
    reader.scroll(by: -(reader.historyCount - 1))
    reader.selectLine(row: 0)
    reader.replace(replayScreen(["new", "one", "repeat", "two", "tag", "repeat", "end", "live"]))
    #expect(reader.selection.map { reader.text(in: $0) } == "repeat")
    #expect(reader.source?.viewport(rowsFromBottom: reader.offset).rows[1].text == "two")

    // The retained copy in the new snapshot cannot identify which of two identical
    // occurrences in the old snapshot a person selected.
    reader = Viewport()
    reader.display(replayScreen(["a", "repeat", "b", "a", "repeat", "b", "live"]))
    reader.scroll(by: -(reader.historyCount - 1))
    reader.selectLine(row: 0)
    reader.replace(replayScreen(["a", "repeat", "b", "live"]))
    #expect(reader.selection == nil)
}

@Test func replacingReplayRequiresExactBytesBetweenUniqueSelectionEndpoints() {
    var reader = Viewport()
    reader.display(replayScreen(["head", "cafe\u{301}", "tail"]))
    reader.selection = .init(anchorRow: 0, anchorColumn: 0, headRow: 2, headColumn: 3)
    reader.replace(replayScreen(["head", "café", "tail"]))
    #expect(reader.offset == 0)
    #expect(reader.selection == nil)
}

@Test func adoptingNewShellKeepsRepeatedScreenRowsAndDropsUnusedSelection() {
    let size = Terminal.Size(columns: 12, rows: 10)
    var terminal = Terminal(size: size)
    _ = terminal.write("one\r\nsame\r\nend\r\none\r\nsame\r\nend".utf8)
    var selected = Viewport()
    selected.display(terminal.snapshot())
    selected.selection = .init(anchorRow: 4, anchorColumn: 0, headRow: 4, headColumn: 3)
    var padding = selected
    padding.selection = .init(anchorRow: 9, anchorColumn: 0, headRow: 9, headColumn: 1)
    terminal.startNewShell(at: size)
    let screen = terminal.snapshot()
    selected.replace(screen, archivingMainScreen: true)
    padding.replace(screen, archivingMainScreen: true)
    selected.scroll(by: -selected.historyCount)
    #expect(selected.selection == .init(anchorRow: 4, anchorColumn: 0, headRow: 4, headColumn: 3))
    #expect(padding.selection == nil)
}

@Test func linksGoWhereTheirURIsSayWhateverTheirTextShows() throws {
    func link(_ uri: String) -> Terminal.Link? {
        var terminal = Terminal(size: .init(columns: 4, rows: 1))
        _ = terminal.write("\u{1b}]8;;\(uri)\u{1b}\\x".utf8)
        let snapshot = terminal.snapshot()
        return snapshot.link(for: snapshot.rows[0][0].style)
    }
    let docs = try #require(URL(string: "https://example.com/docs"))
    #expect(link("https://example.com/docs")?.destination == .web(docs))
    #expect(link("ssh://devbox")?.openableURL == URL(string: "ssh://devbox"))
    #expect(link("mailto:bird@example.com")?.destination == .app(try #require(URL(string: "mailto:bird@example.com"))))
    let file = try #require(link("file://devbox/tmp/a%20b"))
    #expect(file.destination == .file(path: "/tmp/a b"))
    #expect(file.openableURL == nil && file.copiedText == "/tmp/a b" && file.copyTitle == "Copy Path")
    for uri in ["http:///nowhere", "JavaScript:alert(1)", "data:text/html,hi", "example.com/docs", "file://devbox"] {
        #expect(link(uri)?.destination == .inert, "\(uri)")
    }
    #expect(link("https://example.com/\u{202E}gpj.exe")?.displayedDestination == "https://example.com/%E2%80%AEgpj.exe")
    #expect(link("file://devbox/home/robin/thrush/Sources/Thrush/View/TerminalMetalView%2BLinks.swift")?.displayedDestination
        == "file://devbox/home/robin/thrush/Sources/Thrush/View/TerminalMetalView+Links.swift")
    #expect(link("https://paypal.com%2F@evil.com/a%20b%7e%25%3f")?.displayedDestination == "https://paypal.com%2F@evil.com/a%20b~%25%3f")
    let long = try #require(link("https://example.com/" + String(repeating: "a", count: 300) + "/end")?.displayedDestination)
    #expect(long.count == 160 && long.hasPrefix("https://example.com/aaa") && long.hasSuffix("aaa/end"))
}

@MainActor @Test func linksHitOnlyTheirOwnCellsAndReadAsOneLinkAcrossRows() throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 360, height: 200))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    func open(_ uri: String, id: String = "") -> String { "\u{1b}]8;\(id.isEmpty ? "" : "id=\(id)");\(uri)\u{1b}\\" }
    let close = "\u{1b}]8;;\u{1b}\\"
    var terminal = Terminal(size: .init(columns: 10, rows: 4))
    _ = terminal.write("go \(open("https://example.com/docs", id: "docs"))Security guide\(close).\r\n".utf8)
    _ = terminal.write("\(open("https://a.example"))one\(close) \(open("https://a.example"))two\(close)\r\n".utf8)
    _ = terminal.write("\(open("https://example.com/docs", id: "docs"))more\(close)".utf8)
    view.display(terminal)

    let runs = view.linkRuns()
    let docs = try #require(runs.first?.number)
    #expect(runs.map(\.row) == [0, 1, 2, 2, 3])
    #expect(runs.map(\.columns) == [3..<10, 0..<7, 0..<3, 4..<7, 0..<4])
    #expect(runs.filter { $0.number == docs }.map(\.row) == [0, 1, 3])
    #expect(runs[2].number != runs[3].number)
    #expect(view.linkText(view.linkRuns(of: docs)) == "Security guide more")
    #expect(view.link(row: 1, column: 0)?.link.displayedDestination == "https://example.com/docs")
    #expect(view.rect(of: runs[0]) == view.cellRect(row: 0, column: 3).union(view.cellRect(row: 0, column: 9)))

    func center(_ row: Int, _ column: Int) -> CGPoint {
        let cell = view.cellRect(row: row, column: column)
        return CGPoint(x: cell.midX, y: cell.midY)
    }
    #expect(view.link(at: center(0, 3))?.number == docs)
    #expect(view.link(at: center(0, 2)) == nil)
    #expect(view.link(at: center(1, 7)) == nil)
    let edge = view.cellRect(row: 0, column: 9)
    #expect(view.link(at: CGPoint(x: edge.maxX + 2, y: edge.midY)) == nil)

    // A menu beside the link clears both rows it wraps across, but not the repeat two rows down.
    let wrapped = view.rect(of: runs[0]).union(view.rect(of: runs[1]))
    #expect(view.linkRect(at: center(0, 9)) == wrapped && view.linkRect(at: center(1, 0)) == wrapped)
    #expect(view.linkRect(at: center(3, 0)) == view.rect(of: runs[4]))
    #expect(view.linkRect(at: center(0, 2)) == nil)
}

@MainActor @Test func plainURLsOpenLikeLinksAcrossSoftWrapsButNotLineBreaks() throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 360, height: 300))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    var terminal = Terminal(size: .init(columns: 20, rows: 12))
    _ = terminal.write("see https://example.com/a/long/path ok\r\n".utf8)
    _ = terminal.write("(https://x.y/z). https://ab.c\r\nd\r\n".utf8)
    _ = terminal.write(#"{"u":"https://x.y/q?a=1"} <https://x.y/w>"#.utf8)
    _ = terminal.write("\r\n\u{1b}]8;;https://x.y/sent\u{1b}\\https://x.y/shown\u{1b}]8;;\u{1b}\\ https://en.m/w/A_(b)\r\n".utf8)
    _ = terminal.write("www.x.y ftp://x.y https:// http://".utf8)
    view.display(terminal)

    let links = view.visibleLinks()
    #expect(links.map(\.link.uri) == ["https://example.com/a/long/path", "https://x.y/z", "https://ab.c",
                                      "https://x.y/q?a=1", "https://x.y/w", "https://x.y/sent", "https://en.m/w/A_(b)"])
    #expect(links.map { LinkFinder.isFound($0.number) } == [true, true, true, true, true, false, true])
    let wrapped = links[0]
    #expect(wrapped.runs.map(\.row) == [0, 1] && wrapped.runs.map(\.columns) == [4..<20, 0..<15])
    #expect(view.linkText(wrapped.runs) == "https://example.com/a/long/path")
    #expect(view.link(row: 1, column: 14)?.number == wrapped.number && view.link(row: 1, column: 15) == nil)
    #expect(view.linkRuns(of: wrapped.number) == wrapped.runs)
    #expect(view.linkRuns().map(\.row) == [0, 1, 2, 2, 3, 5, 6, 6, 8, 8, 9])
    #expect(links[1].link.destination == .web(try #require(URL(string: "https://x.y/z"))))
}

@MainActor @Test func aURLAProgramMayHaveCutShortIsNotFound() throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 360, height: 300))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    var terminal = Terminal(size: .init(columns: 20, rows: 8))
    _ = terminal.write("https://a.example/xy\r\nz\r\n".utf8)
    _ = terminal.write("https://b.ex/c│more\r\nhttps://c.ex/d… ok\r\nhttps://d.ex/e|ok\r\n".utf8)
    _ = terminal.write("“https://e.ex/f” ok\r\nhttps://f.ex/é ok".utf8)
    view.display(terminal)

    #expect(view.visibleLinks().map(\.link.uri) == ["https://e.ex/f", "https://f.ex/é"])
}

@MainActor @Test func aURLReadsOnPastTheCellAWideCharacterLeftWhenItWrappedEarly() throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 360, height: 200))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    var terminal = Terminal(size: .init(columns: 20, rows: 3))
    _ = terminal.write("https://x.y/abcdefg界/end ok".utf8)
    view.display(terminal)

    let links = view.visibleLinks()
    #expect(links.map(\.link.uri) == ["https://x.y/abcdefg界/end"])
    #expect(links.first?.runs.map(\.columns) == [0..<19, 0..<6])
}

@MainActor @Test func aFoundURLReadsWholeAcrossTheViewportsEdgeAndKeepsItsNumberWhileItsLineDoes() throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 360, height: 200))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    var terminal = Terminal(size: .init(columns: 10, rows: 3))
    _ = terminal.write("https://a.example/xyz\r\n".utf8)
    view.display(terminal)
    let number = try #require(view.link(row: 0, column: 0)?.number)

    _ = terminal.write("one\r\ntwo".utf8)
    view.display(terminal)
    let top = try #require(view.link(row: 0, column: 0))
    #expect(top.number == number && top.link.uri == "https://a.example/xyz")
    #expect(view.linkRuns().map(\.columns) == [0..<1])

    view.setHistoryOffset(2)
    #expect(view.link(row: 0, column: 0)?.number == number)
    #expect(view.linkRuns().map(\.row) == [0, 1, 2])

    _ = terminal.write("\u{1b}[2J\u{1b}[Hhttps://b.example".utf8)
    view.setHistoryOffset(0)
    view.display(terminal)
    let replaced = view.visibleLinks()
    #expect(replaced.map(\.link.uri) == ["https://b.example"] && replaced.first?.number != number)
}

// MARK: Scrolling

/// A 40-row grid of 10 px rows. The keyboard covers 19 rows, so 21 stay uncovered.
private let keyboard = 190

private func phone(_ terminal: Terminal, inset: Int = keyboard) -> Viewport {
    var viewport = Viewport()
    viewport.layout(height: terminal.size.rows * 10, rowHeight: 10, padding: 0, inset: inset)
    viewport.display(terminal.snapshot())
    return viewport
}

private extension Viewport {
    mutating func cover(_ inset: Int) { layout(height: height, rowHeight: rowHeight, padding: 0, inset: inset) }
}

private func shell(rows: Int = 40, lines: Int = 60) -> Terminal {
    var terminal = Terminal(size: .init(columns: 20, rows: rows))
    for i in 0..<lines { _ = terminal.write("row \(i)\r\n".utf8) }
    _ = terminal.write("$ ".utf8)
    return terminal
}

/// A coding agent's page: its conversation, an input box at row 36 holding the cursor, and a footer.
private func agent(mouse: Bool = false) -> Terminal {
    var terminal = Terminal(size: .init(columns: 20, rows: 40))
    _ = terminal.write("\u{1b}[?1049h\(mouse ? "\u{1b}[?1000h" : "")".utf8)
    for row in 0..<36 { _ = terminal.write("\u{1b}[\(row + 1);1Hturn \(row)".utf8) }
    _ = terminal.write("\u{1b}[38;1Hfooter\u{1b}[39;1Hmodel\u{1b}[37;1H> ".utf8)
    return terminal
}

/// The text of the line at the canvas's top.
private func topLine(_ viewport: Viewport) -> String? {
    viewport.source?.viewport(rowsFromBottom: viewport.offset).rows[viewport.lift / viewport.rowHeight].text
}

@Test func latestShowsTheContentsEndAboveTheKeyboard() {
    var terminal = shell()
    var viewport = phone(terminal)
    #expect(viewport.lift == keyboard && viewport.isAtLatest)
    #expect(topLine(viewport) == "row 40")
    viewport.cover(0)
    #expect(viewport.lift == 0 && topLine(viewport) == "row 21")

    terminal = agent()
    viewport = phone(terminal)
    // The footer's last row ends at the keyboard's top.
    #expect(viewport.position == 390 - 210 && viewport.isAtLatest)
}

@Test func vimsCursorWinsUntilItsStatusLineFitsThenTheViewRisesOnce() {
    var terminal = Terminal(size: .init(columns: 20, rows: 40))
    _ = terminal.write("\u{1b}[?1049h".utf8)
    for row in 0..<39 { _ = terminal.write("\u{1b}[\(row + 1);1H~".utf8) }
    _ = terminal.write("\u{1b}[40;1Hfile 1,1\u{1b}[H".utf8)
    var viewport = phone(terminal)
    for row in 0..<19 {
        _ = terminal.write("\u{1b}[\(row + 1);1H".utf8)
        viewport.display(terminal.snapshot())
        #expect(viewport.position == 0, "Cursor at row \(row)")
    }
    _ = terminal.write("\u{1b}[20;1H".utf8)
    viewport.display(terminal.snapshot())
    #expect(viewport.position == 190)
    _ = terminal.write("\u{1b}[40;1H:".utf8)
    viewport.display(terminal.snapshot())
    #expect(viewport.position == 190 && viewport.isAtLatest)
}

@Test func aHiddenCursorMovingWithinTheLatestLeavesTheViewStill() {
    var terminal = Terminal(size: .init(columns: 20, rows: 40))
    _ = terminal.write("\u{1b}[?1049h\u{1b}[?25l".utf8)
    for row in 0..<40 { _ = terminal.write("\u{1b}[\(row + 1);1Hcpu \(row)".utf8) }
    _ = terminal.write("\u{1b}[H".utf8)
    var viewport = phone(terminal)
    for row in [16, 0, 16, 0] {
        _ = terminal.write("\u{1b}[\(row + 1);1H".utf8)
        viewport.display(terminal.snapshot())
        #expect(viewport.position == 0 && viewport.isAtLatest, "Cursor at row \(row)")
    }
}

@Test func aClearedScreenRestsAtItsTopWithTheKeyboardUp() {
    var terminal = shell()
    var viewport = phone(terminal)
    _ = terminal.write("\u{1b}[H\u{1b}[2J$ ".utf8)
    viewport.display(terminal.snapshot())
    let screenTop = viewport.historyCount * 10
    #expect(viewport.position == screenTop && viewport.isAtLatest)
    viewport.scroll(by: 50)
    #expect(viewport.position == screenTop)
    viewport.scroll(by: -50)
    #expect(viewport.position == screenTop - 50 && !viewport.isAtLatest)
}

@Test func outputHoldsTheLineUnderAScrollAndAShortPullSettlesAtTheLatest() {
    var terminal = shell(rows: 10, lines: 30)
    var viewport = phone(terminal, inset: 0)
    #expect(viewport.position == 210)
    viewport.beginScroll(toward: -1, programTakesScrolling: false)
    viewport.scroll(to: 150)
    for i in 30..<33 { _ = terminal.write("\r\nrow \(i)".utf8) }
    viewport.display(terminal.snapshot())
    #expect(viewport.position == 150 && topLine(viewport) == "row 15")
    viewport.endScroll()
    #expect(viewport.position == 150 && !viewport.isAtLatest)

    viewport.beginScroll(toward: 1, programTakesScrolling: false)
    viewport.scroll(to: 236)
    #expect(viewport.resting(at: 236) == 240 && viewport.resting(at: 234) == 234)
    viewport.endScroll()
    #expect(viewport.position == 240 && viewport.isAtLatest)
}

@Test func aScrollOverTheScreenStopsAtItsEdgeAndTheNextPasses() {
    let terminal = agent(mouse: true)
    var viewport = phone(terminal)
    #expect(viewport.scroll(by: -250, programTakesScrolling: true) == 0)
    #expect(viewport.position == 0 && !viewport.isAtLatest)

    viewport.beginScroll(toward: -25, programTakesScrolling: true)
    #expect(viewport.passes)
    #expect(viewport.pass(-25) == -2)
    #expect(viewport.pass(-7) == -1)
    #expect(viewport.pass(4) == 0, "A turn back drops what the other way left over.")
    #expect(viewport.pass(8) == 1)
    viewport.endScroll()
    #expect(viewport.position == 0)
}

@Test func aReleaseBesideTheScreensEdgeRestsOnItAndAStopJustInsideHistoryScrollsHistory() {
    var viewport = phone(agent(mouse: true))
    viewport.scroll(by: 4 - viewport.position, programTakesScrolling: true)
    viewport.beginScroll(toward: -25, programTakesScrolling: true)
    #expect(!viewport.passes, "Only a scroll that begins on the edge passes.")
    #expect(viewport.resting(at: 4) == 0 && viewport.resting(at: 6) == 6)
    viewport.scroll(to: viewport.resting(at: 4))
    viewport.endScroll()
    viewport.beginScroll(toward: -25, programTakesScrolling: true)
    #expect(viewport.passes)
    viewport.endScroll()

    var terminal = shell()
    _ = terminal.write("\u{1b}[?1000h".utf8)
    viewport = phone(terminal)
    viewport.scroll(by: 207 - viewport.position)
    viewport.beginScroll(toward: -10, programTakesScrolling: true)
    #expect(!viewport.passes)
    viewport.scroll(to: 197)
    viewport.endScroll()
    #expect(viewport.position == 197)
}

@Test func aReaderOverTheLiftedScreenKeepsTheirLineThroughATurnWithTheKeyboardUp() {
    var viewport = Viewport()
    viewport.layout(height: 200, rowHeight: 10, padding: 0, inset: 120)
    viewport.display(shell().snapshot())
    viewport.scroll(by: 350 - viewport.position)
    let line = topLine(viewport)
    #expect(line == "row 35" && !viewport.isAtLatest)
    viewport.layout(height: 400, rowHeight: 10, padding: 0, inset: 190)
    #expect(topLine(viewport) == line && !viewport.isAtLatest)
    viewport.layout(height: 200, rowHeight: 10, padding: 0, inset: 120)
    #expect(topLine(viewport) == line && !viewport.isAtLatest)
}

@Test func aKeyboardTallerThanTheCanvasLeavesTheLastRowInView() {
    let viewport = phone(shell(), inset: 500)
    #expect(viewport.isAtLatest && viewport.range(programTakesScrolling: false).upperBound == 600)
    #expect(topLine(viewport) == "$ ")
}

@Test func aPassGoesQuietWhenTheProgramStopsTakingScrollingAndAScrollFromHistoryStaysOnTheView() {
    var terminal = shell(rows: 10, lines: 30)
    _ = terminal.write("\u{1b}[?1000h".utf8)
    var viewport = phone(terminal, inset: 0)
    viewport.beginScroll(toward: 30, programTakesScrolling: true)
    #expect(viewport.passes && viewport.pass(30) == 3)
    _ = terminal.write("\u{1b}[?1000l".utf8)
    viewport.display(terminal.snapshot())
    #expect(viewport.pass(30) == 0)
    viewport.endScroll()

    _ = terminal.write("\u{1b}[?1000h".utf8)
    viewport.display(terminal.snapshot())
    viewport.scroll(by: -120)
    #expect(viewport.scroll(by: 40, programTakesScrolling: true) == 0)
    #expect(viewport.position == 130)
}

@Test func aScreenSwitchEndsTheScrollAndGoesToTheLatestFromTheNewScreensTop() {
    var terminal = shell()
    var viewport = phone(terminal)
    viewport.beginScroll(toward: -1, programTakesScrolling: false)
    viewport.scroll(to: 50)
    _ = terminal.write("\u{1b}[?1049h".utf8)
    for row in 0..<36 { _ = terminal.write("\u{1b}[\(row + 1);1Hturn \(row)".utf8) }
    _ = terminal.write("\u{1b}[38;1Hfooter\u{1b}[37;1H> ".utf8)
    viewport.display(terminal.snapshot())
    #expect(!viewport.isScrolling && viewport.position == 380 - 210)
    _ = terminal.write("\u{1b}[?1049l".utf8)
    viewport.display(terminal.snapshot())
    #expect(viewport.lift == keyboard && viewport.isAtLatest)
}

@Test func aScrollEndsOnce() {
    var viewport = phone(shell())
    viewport.beginScroll(toward: -1, programTakesScrolling: false)
    viewport.scroll(to: 100)
    viewport.endScroll()
    viewport.endScroll()
    #expect(viewport.position == 100 && !viewport.isAtLatest)
    viewport.beginScroll(toward: -1, programTakesScrolling: false)
    viewport.scrollToLatest()
    #expect(!viewport.isScrolling && viewport.isAtLatest)
    viewport.endScroll()
    #expect(viewport.isAtLatest)
}

@Test func hidingTheKeyboardHoldsAPlaceInHistoryAndBringsOneOverTheScreenToTheLatest() {
    var viewport = phone(shell())
    viewport.scroll(by: -140)
    #expect(viewport.position == 260 && !viewport.isAtLatest)
    viewport.cover(0)
    #expect(viewport.position == 210 && viewport.isAtLatest)

    viewport.cover(keyboard)
    viewport.scroll(by: -300)
    viewport.cover(0)
    #expect(viewport.position == 100 && !viewport.isAtLatest)
}

@Test func aFullScreenPageHoldsStillUnderAPlaceWhileTheProgramScrollsIt() {
    var terminal = agent()
    var viewport = phone(terminal)
    viewport.scroll(by: -180, programTakesScrolling: true)
    #expect(viewport.position == 0 && !viewport.isAtLatest)
    _ = terminal.write("\u{1b}[1;36r\u{1b}[36;1H".utf8)
    for i in 0..<5 {
        _ = terminal.write("\nreply \(i)\u{1b}[37;3H".utf8)
        _ = terminal.write("\u{1b}[36;1H".utf8)
        viewport.display(terminal.snapshot())
        #expect(viewport.position == 0 && !viewport.isAtLatest)
    }
    #expect(topLine(viewport) == "turn 5")
}

@Test func aResizeThatEditsTheTopLineHoldsThePlaceNearIt() {
    var old = Terminal(size: .init(columns: 20, rows: 4))
    for i in 0..<24 { _ = old.write("Line \(i)\r\n".utf8) }
    var viewport = Viewport()
    viewport.display(old.snapshot())
    viewport.scroll(by: -2)
    #expect(topLine(viewport) == "Line 19")

    var next = Terminal(size: .init(columns: 20, rows: 5))
    for i in 0..<24 { _ = next.write("\(i == 19 ? "Changed 19" : "Line \(i)")\r\n".utf8) }
    viewport.display(next.snapshot())
    // The edited line is gone, so the view rests on the nearest line that remains, not history's oldest.
    #expect(topLine(viewport) == "Line 20")
}
