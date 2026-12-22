import Testing
@testable import ThrushCore

private let esc = "\u{1b}"
private func open(_ uri: String, id: String? = nil) -> String { "\(esc)]8;\(id.map { "id=\($0)" } ?? "");\(uri)\u{07}" }
private let close = "\(esc)]8;;\u{07}"

private func terminal(_ text: String, columns: Int = 12, rows: Int = 3) -> Terminal {
    var terminal = Terminal(size: .init(columns: columns, rows: rows))
    _ = terminal.write(text.utf8)
    return terminal
}

@Test func underlineStylesColorsAndOverlineRoundTripThroughDECRQSS() {
    var terminal = terminal("\(esc)[4:3;58;2;1;2;3;53;31mA\(esc)[21;58;5;9;55mB\(esc)[4:0mC\(esc)[4;59mD")
    let row = terminal.snapshot().rows[0]
    #expect(row[0].style.underline == .curly)
    #expect(row[0].style.underlineColor == .rgb(1, 2, 3))
    #expect(row[0].style.overline)
    #expect(row[1].style.underline == .double)
    #expect(row[1].style.underlineColor == .indexed(9))
    #expect(!row[1].style.overline)
    #expect(row[2].style.underline == .none)
    #expect(row[3].style.underline == .single)
    #expect(row[3].style.underlineColor == .default)

    let reply = terminal.write("\(esc)[4:5;58:2::7:8:9;53m\(esc)P$qm\(esc)\\".utf8)
    #expect(String(decoding: reply, as: UTF8.self) == "\(esc)P1$r0;4:5;53;31;58;2;7;8;9m\(esc)\\")
}

@Test func linksShareANumberOnlyWhenTheyShareAnId() {
    let text = open("https://a.example", id: "x") + "a" + close + "b" + open("https://a.example", id: "x") + "c"
        + open("https://a.example") + "d" + open("https://a.example") + "e" + close + "f"
    let snapshot = terminal(text).snapshot()
    let row = snapshot.rows[0]
    #expect(row[0].style.link != 0)
    #expect(row[0].style.link == row[2].style.link)
    #expect(row[1].style.link == 0)
    #expect(row[3].style.link != row[4].style.link)
    #expect(row[5].style.link == 0)
    #expect(snapshot.link(for: row[2].style)?.id == "x")
    #expect(snapshot.link(for: row[4].style)?.id == nil)
    #expect(snapshot.link(for: row[4].style)?.uri == "https://a.example")
}

@Test func linksWithTheSameIdShareANumberOnlyWhenTheirBytesMatch() {
    let composed = "https://a.example/caf\u{e9}", decomposed = "https://a.example/cafe\u{301}"
    let snapshot = terminal(open(composed, id: "x") + "a" + open(decomposed, id: "x") + "b").snapshot()
    let row = snapshot.rows[0]
    #expect(row[0].style.link != 0)
    #expect(row[0].style.link != row[1].style.link)
    #expect(snapshot.link(for: row[0].style).map { Array($0.uri.utf8) } == Array(composed.utf8))
    #expect(snapshot.link(for: row[1].style).map { Array($0.uri.utf8) } == Array(decomposed.utf8))
}

@Test func linksOutsideTheLengthLimitsStayPlainText() {
    let uri = "https://a.example/" + String(repeating: "a", count: 2065)
    let id = String(repeating: "i", count: 250)
    let text = open(uri, id: id) + "a" + open(uri + "a") + "b" + open(uri, id: id + "i") + "c"
    let snapshot = terminal(text).snapshot()
    #expect(snapshot.link(for: snapshot.rows[0][0].style)?.uri == uri)
    #expect(snapshot.link(for: snapshot.rows[0][0].style)?.id == id)
    #expect(snapshot.rows[0][1].style.link == 0)
    #expect(snapshot.rows[0][2].style.link == 0)
}

@Test func renditionResetsAndCursorRestoresKeepTheOpenLink() {
    let text = open("https://a.example") + "\(esc)[1;4ma\(esc)[0mb\(esc)7" + close + "\(esc)8c\(esc)7"
        + open("https://b.example") + "\(esc)8d\(esc)[!pe"
    let snapshot = terminal(text).snapshot()
    let row = snapshot.rows[0]
    #expect(snapshot.link(for: row[0].style)?.uri == "https://a.example")
    #expect(row[1].style.link == row[0].style.link)
    #expect(!row[1].style.bold && row[1].style.underline == .none)
    #expect(row[2].style.link == 0)
    #expect(snapshot.link(for: row[3].style)?.uri == "https://b.example")
    #expect(row[4].style.link == 0)
}

@Test func reopeningLinksReusesNumbersThatNoCellHolds() {
    // The first link scrolls into history, then thousands of links each replace the last one's cell.
    var terminal = terminal(open("https://kept.example") + "k" + close + "\r\n\n\n")
    var largest: UInt32 = 0
    for index in 0..<5_000 {
        _ = terminal.write((open("https://\(index).example") + "x\r").utf8)
        largest = max(largest, terminal.snapshot().rows[2][0].style.link)
    }
    let snapshot = terminal.snapshot()
    #expect(largest <= 130)
    #expect(snapshot.link(for: snapshot.rows[2][0].style)?.uri == "https://4999.example")
    #expect(snapshot.link(for: snapshot.history[0][0].style)?.uri == "https://kept.example")
}

@Test func aFullTableTakesNewLinksOnceItsOldOnesAreGone() {
    // Every number is held until the erases let the old links go.
    var terminal = Terminal(size: .init(columns: 80, rows: 24))
    let line = (0..<80).map { open("https://\($0).example") + "x" }.joined() + close + "\r\n"
    for _ in 0..<(65_536 / 80 + 1) { _ = terminal.write(line.utf8) }
    _ = terminal.write("\(esc)[3J\(esc)[2J\(esc)[H".utf8)
    var plain = 0
    for index in 0..<200 {
        _ = terminal.write((open("https://later.example/\(index)") + "y" + close + "\r\n").utf8)
        let snapshot = terminal.snapshot()
        if snapshot.rows[snapshot.cursorRow - 1][0].style.link == 0 { plain += 1 }
    }
    #expect(plain == 0)
}

@Test func replayRestoresEveryLinkAndKeepsIdentifiedLinksWhole() {
    let normal = "\(esc)[4:3;58;5;2;53m" + open("https://a.example", id: "x") + "wrapped link text" + close
        + "\(esc)[0m\r\n" + open("https://b.example") + "one" + close + " " + open("https://b.example") + "two"
        + "\r\n\n\n"
    var original = terminal(normal, columns: 8, rows: 4)
    var resumed = Terminal(size: original.size)
    _ = resumed.write(original.replay())
    expectSameLinks(original.snapshot(), resumed.snapshot())
    let identified = resumed.snapshot().history[0][0].style.link
    #expect(identified != 0 && resumed.snapshot().history[2][0].style.link == identified)

    // The alternate screen replays too, and so does the normal screen behind it.
    _ = original.write(("\(esc)[?1049h" + open("https://c.example", id: "y") + "alt").utf8)
    resumed = Terminal(size: original.size)
    _ = resumed.write(original.replay())
    expectSameLinks(original.snapshot(), resumed.snapshot())
    _ = original.write("\(esc)[?1049lafter".utf8)
    _ = resumed.write("\(esc)[?1049lafter".utf8)
    expectSameLinks(original.snapshot(), resumed.snapshot())
}

@Test func replayKeepsALinkWithoutAnIdWhole() {
    // An erased cell between the link's text, the column a wrapping wide glyph skips, and text outside the link
    // printed between two places one opening reached.
    for (text, columns) in [(open("https://a.example") + "a\(esc)[41m\(esc)[X\(esc)[C\(esc)[mb", 8),
                            (open("https://a.example") + "abc界", 4),
                            (open("https://a.example") + "a\(esc)[3Gb" + close + "\(esc)[2Gx", 8)] {
        let original = terminal(text, columns: columns)
        var resumed = Terminal(size: original.size)
        _ = resumed.write(original.replay())
        expectSameLinks(original.snapshot(), resumed.snapshot())
    }
}

private func expectSameLinks(_ before: Terminal, _ after: Terminal) {
    #expect(before.history.count == after.history.count)
    // Numbers can differ, but text in one link stays in one link.
    var numbers: [UInt32: UInt32] = [:], originals: [UInt32: UInt32] = [:]
    for index in 0..<(before.history.count + before.rows.count) {
        let (old, new) = (before.row(atAbsoluteIndex: index), after.row(atAbsoluteIndex: index))
        for column in 0..<before.size.columns {
            #expect(old[column].text == new[column].text, "row \(index) column \(column)")
            // A replay gives a link without an id one of its own.
            let (target, resumedTarget) = (before.link(for: old[column].style), after.link(for: new[column].style))
            #expect(target?.uri == resumedTarget?.uri && (target?.id).map { $0 == resumedTarget?.id } != false,
                    "row \(index) column \(column)")
            let (link, resumedLink) = (old[column].style.link, new[column].style.link)
            #expect(numbers[link, default: resumedLink] == resumedLink && originals[resumedLink, default: link] == link,
                    "row \(index) column \(column)")
            (numbers[link], originals[resumedLink]) = (resumedLink, link)
            var (oldStyle, newStyle) = (old[column].style, new[column].style)
            (oldStyle.link, newStyle.link) = (0, 0)
            #expect(oldStyle == newStyle, "row \(index) column \(column)")
        }
    }
}

/// Past ASCII, a URL runs through letters, marks and digits and ends at the symbols and punctuation that text
/// sets beside it. A symbol may be a border or an emoji a program drew over the rest, so that URL isn't found.
@Test func aURLEndsAtTheSymbolOrPunctuationBesideIt() {
    let lines = ["│https://a.ex/b│ ok", "https://b.ex/c—and", "https://c.ex/d… ok", "https://d.ex/e→f",
                 "• https://e.ex/f • g", "见 https://f.ex/g。下", "https://g.ex/h，和", "「https://h.ex/i」",
                 "https://i.ex/j🎉 ok", "https://j.ex/cafe\u{301}/٣ ok"]
    var terminal = Terminal(size: .init(columns: 40, rows: lines.count))
    _ = terminal.write(lines.joined(separator: "\r\n").utf8)
    var finder = LinkFinder()
    #expect(finder.find(in: terminal.snapshot(), rows: 0..<lines.count).map(\.link.uri)
        == ["https://b.ex/c", "https://e.ex/f", "https://f.ex/g", "https://g.ex/h", "https://h.ex/i",
            "https://j.ex/cafe\u{301}/٣"])
}

private extension Viewport {
    /// A viewport with no canvas, showing `terminal` at the latest.
    init(showing terminal: Terminal) {
        self.init()
        display(terminal.snapshot())
    }
}

@Test func aLinkReadsAsOneAcrossTheRowsItWrapsOrSharesAnIdOn() throws {
    let docs = open("https://example.com/docs", id: "docs")
    var viewport = Viewport(showing: terminal("go \(docs)Security guide\(close).\r\n"
        + "\(open("https://a.example"))one\(close) \(open("https://a.example"))two\(close)\r\n\(docs)more\(close)",
        columns: 10, rows: 4))
    let runs = viewport.runs()
    let number = try #require(runs.first?.number)
    #expect(runs.map(\.row) == [0, 1, 2, 2, 3])
    #expect(runs.map(\.columns) == [3..<10, 0..<7, 0..<3, 4..<7, 0..<4])
    #expect(viewport.linkRuns(of: number).map(\.row) == [0, 1, 3])
    #expect(runs[2].number != runs[3].number)
    #expect(viewport.linkText(viewport.linkRuns(of: number)) == "Security guide more")
    #expect(viewport.link(in: .init(row: viewport.top + 1, column: 0))?.link.displayedDestination
        == "https://example.com/docs")
}

@Test func plainURLsAreFoundAcrossSoftWrapsButNotLineBreaks() {
    var terminal = Terminal(size: .init(columns: 20, rows: 12))
    _ = terminal.write("see https://example.com/a/long/path ok\r\n".utf8)
    _ = terminal.write("(https://x.y/z). https://ab.c\r\nd\r\n".utf8)
    _ = terminal.write(#"{"u":"https://x.y/q?a=1"} <https://x.y/w>"#.utf8)
    _ = terminal.write("\r\n\(open("https://x.y/sent"))https://x.y/shown\(close) https://en.m/w/A_(b)\r\n".utf8)
    _ = terminal.write("www.x.y ftp://x.y https:// http://".utf8)
    var viewport = Viewport(showing: terminal)

    let links = viewport.visibleLinks()
    #expect(links.map(\.link.uri) == ["https://example.com/a/long/path", "https://x.y/z", "https://ab.c",
                                      "https://x.y/q?a=1", "https://x.y/w", "https://x.y/sent", "https://en.m/w/A_(b)"])
    #expect(links.map { LinkFinder.isFound($0.number) } == [true, true, true, true, true, false, true])
    let wrapped = links[0]
    #expect(wrapped.runs.map(\.row) == [0, 1] && wrapped.runs.map(\.columns) == [4..<20, 0..<15])
    #expect(viewport.linkText(wrapped.runs) == "https://example.com/a/long/path")
    #expect(viewport.link(in: .init(row: viewport.top + 1, column: 14))?.number == wrapped.number)
    #expect(viewport.link(in: .init(row: viewport.top + 1, column: 15)) == nil)
    #expect(viewport.linkRuns(of: wrapped.number) == wrapped.runs)
    #expect(viewport.runs().map(\.row) == [0, 1, 2, 2, 3, 5, 6, 6, 8, 8, 9])
    #expect(links[1].link.destination == .web)
}

@Test func aURLAProgramMayHaveCutShortIsNotFound() {
    let full = "http://example.com/xxxxxxxxxx\r\nhttp://example.com/\(String(repeating: "x", count: 39))\r\n"
    var terminal = Terminal(size: .init(columns: 29, rows: 12))
    _ = terminal.write(full.utf8)
    _ = terminal.write("https://b.ex/c│more\r\nhttps://c.ex/d… ok\r\nhttps://d.ex/e|ok\r\n".utf8)
    _ = terminal.write("“https://e.ex/f” ok\r\nhttps://f.ex/é ok\r\n⟨https://g.ex/h⟩ ok\r\n".utf8)
    _ = terminal.write("https://h.ex/i\u{1FB00} ok\r\nhttps://0x7f.1/ ok".utf8)
    var viewport = Viewport(showing: terminal)
    #expect(viewport.visibleLinks().map(\.link.uri) == [
        "http://example.com/xxxxxxxxxx", "http://example.com/" + String(repeating: "x", count: 39),
        "https://e.ex/f", "https://f.ex/é", "https://g.ex/h",
    ])

    // A full-screen program breaks its own long lines, so a URL that fills its row may go on past it.
    _ = terminal.write("\(esc)[?1049h\(esc)[H\(full)".utf8)
    viewport.display(terminal.snapshot())
    #expect(viewport.visibleLinks().isEmpty)
}

@Test func aFoundURLWithAUnicodeHostIsNotALink() {
    var terminal = Terminal(size: .init(columns: 40, rows: 4))
    _ = terminal.write("https://\u{FB01}le.com/ https://\u{17F}ite.com/\r\nhttps://\u{212A}elvin.com/ https://ok.com/\r\n".utf8)
    _ = terminal.write("\(open("https://\u{FB01}le.com/"))sent\(close)".utf8)
    var viewport = Viewport(showing: terminal)
    // A program's link that only copies is still a link.
    #expect(viewport.visibleLinks().map(\.link.uri) == ["https://ok.com/", "https://\u{FB01}le.com/"])
}

@Test func aURLReadsOnPastTheCellAWideCharacterLeftWhenItWrappedEarly() {
    var viewport = Viewport(showing: terminal("https://x.y/abcdefg界/end ok", columns: 20, rows: 3))
    let links = viewport.visibleLinks()
    #expect(links.map(\.link.uri) == ["https://x.y/abcdefg界/end"])
    #expect(links.first?.runs.map(\.columns) == [0..<19, 0..<6])
}

@Test func aFoundURLReadsWholeAcrossTheViewportsEdgeAndKeepsItsNumberWhileItsLineDoes() throws {
    var terminal = Terminal(size: .init(columns: 10, rows: 3))
    _ = terminal.write("https://a.example/xyz\r\n".utf8)
    var viewport = Viewport(showing: terminal)
    let first = viewport.link(in: .init(row: viewport.top, column: 0))
    let number = try #require(first?.number)

    _ = terminal.write("one\r\ntwo".utf8)
    viewport.display(terminal.snapshot())
    let top = viewport.link(in: .init(row: viewport.top, column: 0))
    #expect(top?.number == number && top?.link.uri == "https://a.example/xyz")
    #expect(viewport.runs().map(\.columns) == [0..<1])

    viewport.scroll(by: -2)
    #expect(viewport.link(in: .init(row: viewport.top, column: 0))?.number == number)
    #expect(viewport.runs().map(\.row) == [0, 1, 2])

    _ = terminal.write("\(esc)[2J\(esc)[Hhttps://b.example".utf8)
    viewport.scrollToLatest()
    viewport.display(terminal.snapshot())
    let replaced = viewport.visibleLinks()
    #expect(replaced.map(\.link.uri) == ["https://b.example"] && replaced.first?.number != number)
}

/// The finder's table of kinds holds Unicode's categories for every assigned character past ASCII.
@Test func theFindersKindsAreUnicodesCategories() {
    var mismatches: [String] = []
    for value in UInt32(0x80)...0x10FFFF {
        guard let scalar = Unicode.Scalar(value) else { continue }
        let properties = scalar.properties
        let expected: LinkFinder.Kind
        switch properties.generalCategory {
        case _ where properties.isWhitespace: expected = .separator
        case .unassigned: continue
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .nonspacingMark,
             .spacingMark, .enclosingMark, .decimalNumber, .letterNumber:
            expected = .letter
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
             .finalPunctuation, .otherPunctuation:
            expected = .separator
        default: expected = .symbol
        }
        if LinkFinder.kind(scalar) != expected { mismatches.append("U+\(String(value, radix: 16))") }
    }
    #expect(mismatches.isEmpty, "\(mismatches.count): \(mismatches.prefix(20))")
}

private func link(_ uri: String) -> Terminal.Link { Terminal.Link(id: nil, uri: uri) }

@Test func aWebLinkHasAPlainHostAndAnOptionalPort() {
    for uri in ["https://example.com/docs", "HTTP://Example.COM", "https://example.com:8080/a?b#c", "https://x.com:65535",
                "https://example.com?q", "https://example.com#f", "http://localhost:3000/", "https://ex_ample.com",
                "https://a-b.c-d.io", "https://1a.example.com", "https://example.com./", "https://127.0.0.1/",
                "https://0.0.0.0", "http://[::1]:3000/", "http://[2001:0db8::1]/", "http://[::]/"] {
        #expect(link(uri).destination == .web, "\(uri)")
    }
}

/// A web URI that names its host in any other form only copies, because a browser may read another host from it.
@Test func aWebURIInAnyOtherFormOnlyCopies() {
    for uri in [
        // A user before `@`, an escape or a Unicode name.
        "https://user:pw@example.com", "https://paypal.com%2F@evil.com/", "https://%65vil.com", "https://münchen.de/x",
        "https://ｇｏｏｇｌｅ.com", "https://good.com／evil.com", "https://a.b。c", "https://ехаmple.com/",
        // Another way to write a number.
        "https://0x7f.1", "https://127.1", "https://2130706433", "https://example.123", "https://1.2.3.4.5",
        "https://01.2.3.4", "https://1.2.3.256", "https://1.2.3.4.", "http://[::ffff:1.2.3.4]/", "http://[::1%25en0]/",
        "http://[abc]/", "http://[]/", "http://[::1/",
        // No host, an empty label or a port that isn't one.
        "https:example.com", "http:/example.com", "https:///example.com", "https://", "https://:80", "https://./",
        "https://a..b/", "https://.example.com", "https://a.b!c.com", "https://x.com:99999", "https://x.com:8a",
        "https://x.com:",
    ] {
        #expect(link(uri).destination == .inert, "\(uri)")
    }
}

@Test func aURIThatCouldHideWhereItGoesOnlyCopies() {
    for uri in ["https://evil.com\\@good.com/", "java\tscript:alert(1)", "https://go\nod.com/", " https://good.com",
                "https://good.com\u{202E}", "https://evil.com/\u{202E}gpj.exe", "ssh://dev\u{200F}box", "mailto:a\u{7F}b",
                "vscode://a\u{85}b", "JavaScript:alert(1)", "data:text/html,hi", "example.com/docs", ":x",
                "1http://x.com", "ht_tp://x.com"] {
        #expect(link(uri).destination == .inert, "\(uri)")
    }
}

/// Any other scheme can launch an app, which shows where it goes first, so the core reads no host for it.
@Test func everyOtherSchemeIsAnAppLink() {
    for uri in ["ssh://devbox", "ssh://münchen.de", "mailto:bird@example.com", "localhost:3000", "vscode://file/a.swift",
                "wss://example.com/socket", "ftp://example.com", "ftp:example.com", "x-app+v1.2:anything"] {
        #expect(link(uri).destination == .app, "\(uri)")
    }
}

@Test func aFileLinkIsItsDecodedPath() {
    #expect(link("file://devbox/tmp/a%20b").destination == .file(path: "/tmp/a b"))
    #expect(link("file:///tmp/%C3%A9?x#y").destination == .file(path: "/tmp/é"))
    #expect(link("FILE:/tmp/a").destination == .file(path: "/tmp/a"))
    #expect(link("file://devbox/tmp/a%20b").copiedText == "/tmp/a b")
    #expect(link("https://example.com/").copiedText == "https://example.com/")
    // A path that's empty, isn't UTF-8, or holds a control a shell could run or a direction mark only copies as is.
    for uri in ["file://devbox", "file://devbox?x", "file:///tmp/%0Arm", "file:///tmp/%FF", "file:///tmp/%7F",
                "file:///tmp/a%E2%80%AEb"] {
        #expect(link(uri).destination == .inert, "\(uri)")
        #expect(link(uri).copiedText == uri)
    }
}

@Test func linksShowWhereTheyGoAsWritten() {
    func shown(_ uri: String) -> String { link(uri).displayedDestination }
    #expect(shown("https://paypal.com%2F@evil.com/a%20b") == "https://paypal.com%2F@evil.com/a%20b")
    // Anything outside visible ASCII shows as escapes, so a lookalike, a control or a direction mark can't disguise
    // where the link goes.
    #expect(shown("https://münchen.de/a b") == "https://m%C3%BCnchen.de/a%20b")
    #expect(shown("ssh://g\u{43E}\u{43E}gle.com") == "ssh://g%D0%BE%D0%BEgle.com")
    #expect(shown("https://example.com/\u{202E}gpj.exe") == "https://example.com/%E2%80%AEgpj.exe")
    #expect(shown("ssh://dev\u{07}box\u{85}") == "ssh://dev%07box%C2%85")
    // A file link only copies, so it shows the path it copies.
    #expect(shown("file://devbox/home/robin/Sources/Thrush/TerminalMetalView%2BLinks.swift")
        == "/home/robin/Sources/Thrush/TerminalMetalView+Links.swift")
    #expect(shown("file:///tmp/caf%C3%A9%20notes.md") == "/tmp/café notes.md")
    let long = shown("https://example.com/" + String(repeating: "a", count: 300) + "/end")
    #expect(long.unicodeScalars.count == 160 && long.hasPrefix("https://example.com/aa") && long.hasSuffix("aa/end"))
    #expect(long.contains("a…a"))
}

@Test func aLocalAddressIsAWebPageOnTheShellsComputer() {
    for (uri, address) in [("http://localhost:5173/", "http://localhost:5173/"),
                           ("HTTP://LocalHost:3000", "HTTP://LocalHost:3000"),
                           ("https://app.localhost:8443/x?y#z", "https://app.localhost:8443/x?y#z"),
                           ("http://127.0.0.1:8000/", "http://127.0.0.1:8000/"), ("http://[::1]:4000", "http://[::1]:4000"),
                           ("http://0.0.0.0:8000/a", "http://localhost:8000/a"),
                           ("http://[::]:8000/", "http://localhost:8000/")] {
        #expect(link(uri).localAddress == address, "\(uri)")
    }
    for uri in ["http://192.168.1.20:3000", "https://example.com", "http://localhost.example.com/", "http://127.evil.com/",
                "http://127.evil.com./", "http://127.1/", "https://user@localhost/", "ssh://localhost",
                "file://localhost/tmp", "localhost:3000"] {
        #expect(link(uri).localAddress == nil, "\(uri)")
    }
}

@Test func localAddressesListWhatProgramsPrintNewestFirstAndOutlastTheScreen() {
    var terminal = Terminal(size: .init(columns: 80, rows: 12))
    var addresses = LocalAddresses()
    func print(_ text: String) {
        _ = terminal.write(text.utf8)
        addresses.read(terminal)
    }
    let vite = "\r\n  \(esc)[32m\(esc)[1mVITE\(esc)[22m v5.4.10\(esc)[39m  "
        + "\(esc)[2mready in \(esc)[0m\(esc)[1m312\(esc)[22m ms\r\n\r\n"
        + "  \(esc)[32m➜\(esc)[39m  \(esc)[1mLocal\(esc)[22m:   "
        + "\(esc)[36mhttp://localhost:\(esc)[1m5173\(esc)[22m/\(esc)[39m\r\n"
        + "  \(esc)[32m➜\(esc)[39m  \(esc)[1mNetwork\(esc)[22m: "
        + "\(esc)[2muse \(esc)[22m\(esc)[1m--host\(esc)[22m\(esc)[2m to expose\(esc)[22m\r\n"
    let next = "   \(esc)[1m\(esc)[38;2;173;127;168m▲ Next.js 15.0.3\(esc)[39m\(esc)[22m\r\n"
        + "   - Local:        http://localhost:3000\r\n   - Network:      http://192.168.1.20:3000\r\n\r\n"
        + " \(esc)[32m\(esc)[1m✓\(esc)[22m\(esc)[39m Ready in 1201ms\r\n"
    print(vite)
    #expect(addresses.addresses == ["http://localhost:5173/"])
    print(next)
    #expect(addresses.addresses == ["http://localhost:3000", "http://localhost:5173/"])
    // What's already listed stays put while other rows change and the screen scrolls or clears.
    print("\(esc)[1;1Hupdated\r\n\n\n\n\n\n\n\n\n\n\n\n")
    print("\(esc)[H\(esc)[2J\(esc)[3J")
    #expect(addresses.addresses == ["http://localhost:3000", "http://localhost:5173/"])
    print(vite)
    #expect(addresses.addresses == ["http://localhost:5173/", "http://localhost:3000"])
    // A program's link counts by where it goes, whatever its text says, and the lower of two rows printed later.
    print("Serving HTTP on :: port 8000 (http://[::]:8000/) ...\r\n"
        + "\(open("http://127.0.0.1:4000/docs"))Open the docs\(close)\r\n")
    #expect(addresses.addresses == ["http://127.0.0.1:4000/docs", "http://localhost:8000/", "http://localhost:5173/",
                                    "http://localhost:3000"])
    // Leaving the alternate screen brings back rows that didn't change, which aren't printed again.
    print("\(esc)[?1049h\(esc)[Hhttp://localhost:9000")
    print("\(esc)[?1049l$ ")
    #expect(addresses.addresses.first == "http://localhost:9000")
    for port in 1...8 { print("http://localhost:\(port)\r\n") }
    #expect(addresses.addresses == (1...8).reversed().map { "http://localhost:\($0)" })
}

private extension Viewport {
    /// Every link's runs, in reading order.
    mutating func runs() -> [LinkRun] { visibleLinks().flatMap(\.runs).sorted { $0.start < $1.start } }
}
