import Foundation
import Testing
import ThrushCore
@testable import Thrush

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
    #expect(view.drawnPart == 7)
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
    fit(view, rows: 3)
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

