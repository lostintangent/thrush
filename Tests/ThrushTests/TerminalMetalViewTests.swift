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
    #expect(view.viewport.part == 7)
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

@MainActor @Test func aProgramThatChangesItsPointerTrackingHasNoButtonsHeld() {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 360, height: 200))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    var terminal = Terminal(size: .init(columns: 30, rows: 10))
    view.onInput = { _ in }
    _ = terminal.write("\u{1b}[?1000;1006h".utf8)
    view.display(terminal)
    #expect(view.reportPointer(.press, button: .left, row: 2, column: 3))
    // While a button the program saw pressed is down, Shift still reports its release. Once the program tracks the
    // pointer another way, it holds no buttons, so Shift keeps the release for a selection.
    _ = terminal.write("\u{1b}[?1002h".utf8)
    view.display(terminal)
    #expect(!view.reportPointer(.release, button: .left, row: 2, column: 3, modifiers: .shift))
}

/// ThrushCore decides where a link goes, and Foundation opens only what it reads the same way.
@Test func foundationOpensOnlyTheLinksItReadsAsTheCoreDoes() {
    func url(_ uri: String) -> URL? { Terminal.Link(id: nil, uri: uri).openableURL }
    #expect(url("https://münchen.de/x")?.host(percentEncoded: false) == "xn--mnchen-3ya.de")
    #expect(url("https://münchen.de/x")?.absoluteString == "https://xn--mnchen-3ya.de/x")
    #expect(Terminal.Link(id: nil, uri: "https://münchen.de/x").displayedDestination == "https://xn--mnchen-3ya.de/x")
    #expect(Terminal.Link(id: nil, uri: "https://a.com。b.com").displayedDestination == "https://a.com%E3%80%82b.com")
    #expect(url("http://[::1]:3000/a")?.port == 3000)
    #expect(url("ssh://devbox") == URL(string: "ssh://devbox"))
    #expect(url("mailto:bird@example.com") == URL(string: "mailto:bird@example.com"))
    let file = Terminal.Link(id: nil, uri: "file://devbox/tmp/a%20b")
    #expect(file.openableURL == nil && file.copyTitle == "Copy Path")
    // Foundation can't make a URL of the first, and reads the others as hosts the core didn't.
    let misread = ["https://good.com／evil.com", "https://evil.com．good.com", "https://evil.com。good.com",
                   "https://evil.com｡good.com", "https://ｇｏｏｇｌｅ.com", "javascript:alert(1)"]
    for uri in misread {
        #expect(url(uri) == nil, "\(uri)")
    }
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
    #expect(links[1].link.destination == .web)
}

@MainActor @Test func aURLAProgramMayHaveCutShortIsNotFound() throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 360, height: 300))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    var terminal = Terminal(size: .init(columns: 20, rows: 10))
    _ = terminal.write("https://a.example/xy\r\nz\r\n".utf8)
    _ = terminal.write("https://b.ex/c│more\r\nhttps://c.ex/d… ok\r\nhttps://d.ex/e|ok\r\n".utf8)
    _ = terminal.write("“https://e.ex/f” ok\r\nhttps://f.ex/é ok\r\n⟨https://g.ex/h⟩ ok\r\n".utf8)
    _ = terminal.write("https://h.ex/i\u{1FB00} ok\r\nhttps://0x7f.1/ ok".utf8)
    view.display(terminal)

    #expect(view.visibleLinks().map(\.link.uri) == ["https://e.ex/f", "https://f.ex/é", "https://g.ex/h"])
}

@MainActor @Test func aFoundURLFoundationReadsAsAnotherHostIsNotALink() throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 360, height: 200))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    var terminal = Terminal(size: .init(columns: 40, rows: 4))
    _ = terminal.write("https://\u{FB01}le.com/ https://\u{17F}ite.com/\r\nhttps://\u{212A}elvin.com/ https://ok.com/\r\n".utf8)
    _ = terminal.write("\u{1b}]8;;https://\u{FB01}le.com/\u{1b}\\sent\u{1b}]8;;\u{1b}\\".utf8)
    view.display(terminal)

    // A program's link that Foundation won't open still copies.
    #expect(view.visibleLinks().map(\.link.uri) == ["https://ok.com/", "https://\u{FB01}le.com/"])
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

