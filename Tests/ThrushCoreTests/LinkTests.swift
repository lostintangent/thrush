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

private func expectSameLinks(_ before: Terminal.Snapshot, _ after: Terminal.Snapshot) {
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
    #expect(finder.find(in: terminal.snapshot(), top: 0, count: lines.count).map(\.link.uri)
        == ["https://b.ex/c", "https://e.ex/f", "https://f.ex/g", "https://g.ex/h", "https://h.ex/i",
            "https://j.ex/cafe\u{301}/٣"])
}

/// The finder's table of kinds holds Unicode's categories for every assigned character past ASCII.
@Test func theFindersKindsAreUnicodesCategories() {
    var mismatches: [String] = []
    for value in UInt32(0x80)...0x10FFFF {
        guard let scalar = Unicode.Scalar(value) else { continue }
        let properties = scalar.properties
        let expected: LinkFinder.Kind
        switch properties.generalCategory {
        case _ where properties.isWhitespace: expected = .space
        case .unassigned: continue
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .nonspacingMark,
             .spacingMark, .enclosingMark, .decimalNumber, .letterNumber:
            expected = .letter
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
             .finalPunctuation, .otherPunctuation:
            expected = .punctuation
        default: expected = .symbol
        }
        if LinkFinder.kind(scalar) != expected { mismatches.append("U+\(String(value, radix: 16))") }
    }
    #expect(mismatches.isEmpty, "\(mismatches.count): \(mismatches.prefix(20))")
}

private func link(_ uri: String) -> Terminal.Link { Terminal.Link(id: nil, uri: uri) }

@Test func linksGoWhereTheirURIsSayWhateverTheirTextShows() {
    for uri in ["https://example.com/docs", "HTTP://Example.COM", "https://user:pw@example.com:8080/a?b#c",
                "https://münchen.de/x", "http://[::1]:3000/", "https://[::ffff:1.2.3.4]", "https://ex_ample.com",
                "https://127.0.0.1/", "https://example.com./", "http://[2001:0db8::1]/", "http://[0:0:0:0:0:0:0:1]/",
                "http://[::]/", "http://[1:2:3:4:5:6:7::]/", "http://[1:2:3:4:5:6:1.2.3.4]/"] {
        #expect(link(uri).destination == .web, "\(uri)")
    }
    for uri in ["ssh://devbox", "mailto:bird@example.com", "localhost:3000", "vscode://file/a.swift",
                "wss://example.com/socket", "ftp://example.com"] {
        #expect(link(uri).destination == .app, "\(uri)")
    }
    #expect(link("file://devbox/tmp/a%20b").destination == .file(path: "/tmp/a b"))
    #expect(link("file:///tmp/%C3%A9?x#y").destination == .file(path: "/tmp/é"))
    #expect(link("file://devbox/tmp/a%20b").copiedText == "/tmp/a b")
    #expect(link("https://example.com/").copiedText == "https://example.com/")
    for uri in ["http:///nowhere", "https://", "JavaScript:alert(1)", "data:text/html,hi", "example.com/docs", ":x",
                "file://devbox", "file:///tmp/%0Arm", "file:///tmp/%FF", "file:///tmp/%7F",
                // Browsers read these as other hosts or other text than Foundation does.
                "https://evil.com\\@good.com/", "java\tscript:alert(1)", "https://go\nod.com/", " https://good.com",
                "https://good.com\u{202E}", "https://evil.com/\u{202E}gpj.exe", "https://go od.com",
                "https://%65vil.com", "https://0x7f.1", "https://127.1",
                "https://1.2.3.4.5", "https://01.2.3.4", "https://1.2.3.256", "https://example.123",
                "https://a.b!c.com", "https://[::1%25en0]", "https://[::1", "https://[]", "https://x.com:99999",
                "https://x.com:8a", "file:///tmp/a%E2%80%AEb",
                // Browsers read a host after these schemes without the slashes, where Foundation reads none.
                "ftp:example.com", "ws:example.com", "wss:example.com", "ftp:///example.com",
                // A name's labels can't be empty, but for the last.
                "https://./", "https://../", "https://a..b/", "https://.münchen.de", "https://.example.com",
                // Neither parser makes the same address of these, if any.
                "http://[::::]/", "http://[1.2.3.4]/", "http://[abc]/", "http://[1::2::3]/", "http://[12345::]/",
                "http://[1:2:3:4:5:6:7:8:9]/", "http://[1:2:3:4::5:6:7:8]/", "http://[::1.2.3.04]/",
                "http://[1.2.3.4::]/", "http://[1:2:3:4:5:6:7:1.2.3.4]/", "http://[:1]/", "http://[1:]/"] {
        #expect(link(uri).destination == .inert, "\(uri)")
    }
}

@Test func linksShowWhereTheyGoInVisibleASCII() {
    func shown(_ uri: String, host: String? = nil) -> String { link(uri).displayedDestination(host: host) }
    #expect(shown("https://example.com/\u{202E}gpj.exe") == "https://example.com/%E2%80%AEgpj.exe")
    #expect(shown("https://münchen.de/a b") == "https://m%C3%BCnchen.de/a%20b")
    #expect(shown("file://devbox/home/robin/Sources/Thrush/TerminalMetalView%2BLinks.swift")
        == "file://devbox/home/robin/Sources/Thrush/TerminalMetalView+Links.swift")
    #expect(shown("https://paypal.com%2F@evil.com/a%20b%7e%25%3f%") == "https://paypal.com%2F@evil.com/a%20b~%25%3f%25")
    let long = shown("https://example.com/" + String(repeating: "a", count: 300) + "/end")
    #expect(long.count == 160 && long.hasPrefix("https://example.com/aaa") && long.hasSuffix("aaa/end"))
    // A host the platform's parser read and the core agrees with takes the written one's place.
    #expect(shown("https://user@münchen.de:8080/a b", host: "xn--mnchen-3ya.de")
        == "https://user@xn--mnchen-3ya.de:8080/a%20b")
    #expect(shown("http://[::1]:3000/", host: "::1") == "http://[::1]:3000/")
    #expect(shown("http://[::ffff:1.2.3.4]/", host: "[::ffff:102:304]") == "http://[::ffff:102:304]/")
    #expect(shown("HTTPS://Example.COM/A", host: "example.com") == "HTTPS://example.com/A")
    #expect(shown("https://GitHub.com/", host: "GitHub.com") == "https://GitHub.com/")
    #expect(shown("https://münchen.de/", host: "xn--other.de.evil.com") == "https://m%C3%BCnchen.de/")
    #expect(shown("https://münchen.de/", host: "xn--a/b.de") == "https://m%C3%BCnchen.de/")
    #expect(shown("https://evil.com/\u{202E}", host: "evil.com") == "https://evil.com/%E2%80%AE")
}

/// A platform parser may write a Unicode name as punycode, an IPv6 address without brackets and either in
/// lowercase, but it opens only the scheme and host the core read, label for label.
@Test func aPlatformParserMustReadTheSchemeAndHostTheCoreRead() {
    #expect(link("https://münchen.de/x").agrees(scheme: "https", host: "xn--mnchen-3ya.de"))
    #expect(link("https://MÜNCHEN.de/x").agrees(scheme: "https", host: "xn--mnchen-3ya.de"))
    #expect(link("https://Example.COM").agrees(scheme: "HTTPS", host: "example.com"))
    #expect(link("http://[::1]:3000").agrees(scheme: "http", host: "::1"))
    #expect(link("http://[::FFFF:1.2.3.4]").agrees(scheme: "http", host: "::ffff:1.2.3.4"))
    #expect(link("http://[::FFFF:1.2.3.4]").agrees(scheme: "http", host: "[::ffff:102:304]"))
    #expect(link("http://[2001:0db8::1]").agrees(scheme: "http", host: "[2001:db8::1]"))
    #expect(link("http://[0:0:0:0:0:0:0:1]").agrees(scheme: "http", host: "[::1]"))
    // A browser writes a Unicode name outside the web as UTF-8 escapes, keeping its case.
    #expect(link("ssh://münchen.de").agrees(scheme: "ssh", host: "m%C3%BCnchen.de"))
    #expect(link("vscode://MÜNCHEN.de/a").agrees(scheme: "vscode", host: "M%C3%9CNCHEN.de"))
    #expect(link("ssh://münchen.de").agrees(scheme: "ssh", host: "xn--mnchen-3ya.de"))
    #expect(link("mailto:bird@example.com").agrees(scheme: "mailto", host: nil))
    #expect(link("localhost:3000").agrees(scheme: "localhost", host: ""))
    #expect(link("https://good.com%2F@evil.com").agrees(scheme: "https", host: "evil.com"))

    #expect(!link("https://example.com").agrees(scheme: "http", host: "example.com"))
    #expect(!link("https://example.com").agrees(scheme: nil, host: "example.com"))
    #expect(!link("https://example.com").agrees(scheme: "https", host: "example.org"))
    #expect(!link("https://example.com").agrees(scheme: "https", host: nil))
    #expect(!link("http://[::1]").agrees(scheme: "http", host: "::2"))
    #expect(!link("http://[::1]").agrees(scheme: "http", host: "[::1"))
    #expect(!link("https://münchen.de").agrees(scheme: "https", host: "m%C3%BCnchen.de"))
    #expect(!link("ssh://münchen.de").agrees(scheme: "ssh", host: "m%C3%BCnchen%2Eevil.de"))
    #expect(!link("javascript:alert(1)").agrees(scheme: "javascript", host: nil))
    // Characters a parser maps to a dot, a slash or ASCII can't move a link to another host.
    #expect(!link("https://good.com／evil.com").agrees(scheme: "https", host: "good.com"))
    #expect(!link("https://evil.com．good.com").agrees(scheme: "https", host: "evil.com.good.com"))
    #expect(!link("https://a.b。c").agrees(scheme: "https", host: "a.b.c"))
    #expect(!link("https://ｇｏｏｇｌｅ.com").agrees(scheme: "https", host: "google.com"))
    #expect(!link("https://１２７.0.0.1").agrees(scheme: "https", host: "127.0.0.1"))
    #expect(link("https://ехаmple.com/").agrees(scheme: "https", host: "xn--mple-43d3a6i.com"))
}
