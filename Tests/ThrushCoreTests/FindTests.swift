import Testing
@testable import ThrushCore
import ThrushFixtures

/// Cells 10 px square, from the canvas's top-left corner.
private let cells = GridMetrics(scale: 1, pointSize: 10, lineHeight: 1, padding: (0, 0, 0, 0), advance: 10, ascent: 8,
                                xHeight: 5, ascender: 7)

/// A Mac's viewport onto `terminal`, whose canvas fits its grid.
private func mac(_ terminal: Terminal) -> Viewport {
    var viewport = Viewport()
    viewport.layout(height: terminal.size.rows * 10, metrics: cells, inset: 0)
    viewport.display(terminal.snapshot())
    return viewport
}

/// The matches of `query` in `text` written to a terminal `columns` wide, as the cells each covers.
private func matches(of query: String, in text: String, columns: Int = 5, matchCase: Bool = false) -> [Selection] {
    let terminal = Terminal(columns: columns, rows: 4, text)
    var viewport = mac(terminal)
    viewport.find(query, matchCase: matchCase, next: true)
    return viewport.matches
}

private func cells(_ anchorRow: Int, _ anchorColumn: Int, _ headRow: Int, _ headColumn: Int) -> Selection {
    Selection(anchor: .init(row: anchorRow, column: anchorColumn), head: .init(row: headRow, column: headColumn))
}

/// The text of the logical line through the current match.
private func currentLine(_ viewport: Viewport) -> String? {
    guard let terminal = viewport.terminal, let index = viewport.currentMatch else { return nil }
    return terminal.text(in: terminal.line(through: viewport.matches[index].anchor.row))
}

@Test func aMatchIsWholeCellsOnOneLineAcrossSoftWrapsAndMatchesNeverOverlap() {
    #expect(matches(of: "error", in: "xxxerror") == [cells(0, 3, 1, 2)])
    #expect(matches(of: "error", in: "xxerr\r\nor") == [])
    #expect(matches(of: "aa", in: "aaa") == [cells(0, 0, 0, 1)])
    #expect(matches(of: "aa", in: "aaaa") == [cells(0, 0, 0, 1), cells(0, 2, 0, 3)])
    // A blank cell reads as a space, and the blanks after a line's last character never match.
    #expect(matches(of: "a  b", in: "a\(esc)[2Cb") == [cells(0, 0, 0, 3)])
    #expect(matches(of: "b ", in: "a\(esc)[2Cb") == [])
    // A wide character's match covers both of its columns.
    #expect(matches(of: "漢字", in: "漢字") == [cells(0, 0, 0, 3)])
    #expect(matches(of: "字", in: "x漢字") == [cells(0, 3, 0, 4)])
    // A cluster matches only whole, and a decomposed é isn't a composed one.
    #expect(matches(of: "e", in: "e\u{301}x") == [])
    #expect(matches(of: "e\u{301}x", in: "e\u{301}x") == [cells(0, 0, 0, 1)])
    #expect(matches(of: "\u{e9}", in: "e\u{301}x") == [])
    #expect(matches(of: "", in: "abc") == [])
    #expect(matches(of: "a\nb", in: "a\r\nb") == [])
}

@Test func withoutMatchCaseFindFoldsCaseOneScalarForOne() {
    #expect(matches(of: "error", in: "Error ERROR error", columns: 20).count == 3)
    #expect(matches(of: "error", in: "Error ERROR error", columns: 20, matchCase: true) == [cells(0, 12, 0, 16)])
    #expect(matches(of: "σίσυφος", in: "ΣΊΣΥΦΟΣ", columns: 20) == [cells(0, 0, 0, 6)])
    #expect(matches(of: "strasse", in: "STRASSE", columns: 20).count == 1)
    #expect(matches(of: "ss", in: "ß", columns: 20) == [])
    // From CaseFolding.txt: capitals one apart and two apart, a final sigma, a letter outside the BMP, the capital
    // sharp s, the Kelvin sign, and scalars that fold to nothing else.
    let folds: [(UInt32, UInt32)] = [(0x410, 0x430), (0x100, 0x101), (0x101, 0x101), (0x17D, 0x17E), (0x3C2, 0x3C3),
                                     (0x10400, 0x10428), (0x1E9E, 0xDF), (0x212A, 0x6B), (0x13F8, 0x13F0),
                                     (0x5B, 0x5B), (0x6F22, 0x6F22)]
    for (scalar, folded) in folds { #expect(Viewport.fold(scalar) == folded) }
}

/// A terminal 20 × 4 whose rows read "error a", "x", "error b", "x", "error c", "x", "x", "x", "error d", "$", so six
/// rows are in history.
private func fourErrors() -> Terminal {
    let terminal = Terminal(columns: 20, rows: 4,
                            "error a\r\nx\r\nerror b\r\nx\r\nerror c\r\nx\r\nx\r\nx\r\nerror d\r\n$")
    return terminal
}

@Test func nextGoesOlderFromTheBottomOfTheCanvasAndBothWrap() {
    var viewport = mac(fourErrors())
    viewport.find("error", matchCase: false, next: true)
    #expect(viewport.matches.map(\.anchor.row) == [0, 2, 4, 8])
    // Matches count from the newest, so the first is number 1.
    #expect(currentLine(viewport) == "error d" && viewport.currentMatchNumber == 1 && viewport.position == 60)
    viewport.find("error", matchCase: false, next: true)
    #expect(currentLine(viewport) == "error c" && viewport.currentMatchNumber == 2)
    viewport.find("error", matchCase: false, next: true)
    viewport.find("error", matchCase: false, next: true)
    #expect(currentLine(viewport) == "error a" && viewport.currentMatchNumber == 4)
    viewport.find("error", matchCase: false, next: true)
    #expect(currentLine(viewport) == "error d" && viewport.position == viewport.latest)
    viewport.find("error", matchCase: false, next: false)
    #expect(currentLine(viewport) == "error a")
    viewport.find("error", matchCase: false, next: false)
    #expect(currentLine(viewport) == "error b")
    // A find before the view shows anything starts on the first content.
    var early = Viewport()
    early.layout(height: 40, metrics: cells, inset: 0)
    early.find("error", matchCase: false, next: true)
    early.display(fourErrors().snapshot())
    #expect(currentLine(early) == "error d")
}

@Test func aLongerQueryKeepsTheCurrentMatchWhileItsTextStillMatches() {
    var viewport = mac(fourErrors())
    viewport.find("error", matchCase: false, next: true)
    viewport.find("error", matchCase: false, next: true)
    #expect(currentLine(viewport) == "error c")
    viewport.find("error c", matchCase: false, next: true)
    #expect(currentLine(viewport) == "error c")
    // With no match, the place stays, and the next query that matches starts from it.
    viewport.find("error cx", matchCase: false, next: true)
    #expect(viewport.matches.isEmpty && viewport.currentMatch == nil)
    viewport.find("error", matchCase: false, next: true)
    #expect(currentLine(viewport) == "error c")
    viewport.find("error d", matchCase: false, next: true)
    #expect(currentLine(viewport) == "error d")
    // Changing Match Case finds again from the same place, and previous with a new query starts at the same match.
    viewport.find("ERROR", matchCase: false, next: false)
    #expect(currentLine(viewport) == "error d")
    viewport.find("ERROR", matchCase: true, next: false)
    #expect(viewport.matches.isEmpty)
}

@Test func findStartsFromTheOldestMatchBelowWhenNoneIsAboveTheCanvasBottom() {
    var viewport = mac(fourErrors())
    viewport.scroll(by: -60)
    #expect(viewport.position == 0)
    viewport.find("error d", matchCase: false, next: true)
    #expect(currentLine(viewport) == "error d")
}

@Test func revealCentersAMatchOffTheCanvasBelowTheBarAndMovesNothingForOneShown() {
    var terminal = Terminal(columns: 20, rows: 4)
    terminal.write((0..<30).map { $0 == 5 ? "needle" : "line \($0)" }.joined(separator: "\r\n"))
    var viewport = mac(terminal)
    #expect(viewport.position == 260)
    viewport.find("needle", matchCase: false, next: true)
    // Row 5's middle, 55 px down the content, sits at the middle of the 40 px canvas.
    #expect(viewport.position == 35)
    viewport.find("needle", matchCase: false, next: true)
    #expect(viewport.position == 35)
    viewport.scrollToLatest()
    viewport.find("needle", matchCase: false, next: true, barHeight: 20)
    #expect(viewport.position == 25)
    // Shown below the bar, it moves nothing, and output away from the latest leaves the place where it is.
    viewport.find("needle", matchCase: false, next: true, barHeight: 20)
    terminal.write("\r\nmore")
    viewport.display(terminal.snapshot())
    #expect(viewport.position == 25)
    // The alternate screen has no history to move through.
    terminal.write("\(esc)[?1049hneedle")
    viewport.display(terminal.snapshot())
    viewport.find("needle", matchCase: false, next: true, barHeight: 20)
    #expect(viewport.currentMatch == 0 && viewport.position == 0)
}

@Test func matchesFollowOutputAsItArrivesAndHistoryEvictsAndClears() {
    var terminal = Terminal(columns: 8, rows: 4, "error 0")
    var viewport = mac(terminal)
    viewport.find("error", matchCase: false, next: true)
    // A match that arrives in pieces, then one that crosses a soft wrap from history into the screen.
    for piece in ["\r\nerr", "or 1", "\r\nxxxxxerro\r\n\r\n\r\n", "\(esc)[1;2Hr"] {
        terminal.write(piece)
        viewport.display(terminal.snapshot())
    }
    #expect(viewport.matches == [cells(0, 0, 0, 4), cells(1, 0, 1, 4), cells(2, 5, 3, 1)])
    // History keeps 1,000 rows, so the oldest go, and with them the current match.
    #expect(currentLine(viewport) == "error 0")
    for line in 0..<1_100 {
        terminal.write("\r\nerror")
        if line % 7 == 0 { viewport.display(terminal.snapshot()) }
    }
    viewport.display(terminal.snapshot())
    #expect(viewport.matches.count == 1_004 && viewport.currentMatch == nil)
    #expect(viewport.matches.allSatisfy { viewport.terminal?.text(in: $0) == "error" })
    var fresh = mac(terminal)
    fresh.find("error", matchCase: false, next: true)
    #expect(viewport.matches == fresh.matches)
    // Find starts again from what the canvas shows.
    viewport.find("error", matchCase: false, next: true)
    #expect(viewport.currentMatch == 1_003)
    terminal.write("\(esc)[3J")
    viewport.display(terminal.snapshot())
    #expect(viewport.matches.count == 4 && viewport.currentMatch == 3)
}

@Test func theCurrentMatchFollowsItsTextThroughAResizeAndAReplayButNotASwitchOrAReset() {
    var terminal = Terminal(columns: 12, rows: 4)
    // A resize leaves the cursor's line for the program to repaint, so the prompt keeps it apart.
    terminal.write(((1...8).map { "say error \($0)" } + ["$"]).joined(separator: "\r\n"))
    var viewport = mac(terminal)
    viewport.find("error", matchCase: false, next: true)
    viewport.find("error", matchCase: false, next: true)
    #expect(currentLine(viewport) == "say error 7")
    terminal.resize(to: .init(columns: 7, rows: 4))
    viewport.display(terminal.snapshot())
    #expect(viewport.matches.count == 8 && currentLine(viewport) == "say error 7")
    #expect(viewport.matches.allSatisfy { viewport.terminal?.text(in: $0) == "error" })

    let replayed = Terminal(resuming: terminal)
    viewport.replace(replayed.snapshot())
    #expect(viewport.matches.count == 8 && currentLine(viewport) == "say error 7")

    terminal.write("\(esc)[?1049hsay error")
    viewport.display(terminal.snapshot())
    #expect(viewport.matches.count == 1 && viewport.currentMatch == nil)
    viewport.find("error", matchCase: false, next: true)
    terminal.write("\(esc)cerror")
    viewport.display(terminal.snapshot())
    #expect(viewport.matches.last.map { viewport.terminal?.text(in: $0) } == "error" && viewport.currentMatch == nil)
}

@Test func eachMatchFindShowsPopsAndSettlesUnlessTheViewReducesMotion() {
    let terminal = Terminal(columns: 20, rows: 2, "an error, an error")
    for reducesMotion in [false, true] {
        var viewport = mac(terminal)
        // The scale of the match in a frame at each refresh of a 120 Hz display from `start` while it plays, which
        // is its own size in a frame with no overlay. While it plays, it moves and asks for the next frame.
        func scales(from start: Double, refreshes: Int = 0) -> [Float?] {
            (0...refreshes).map { refresh in
                let time = start + Double(refresh) / 120
                let frame = viewport.frame(width: 200, height: 20, theme: .dark, at: time,
                                           reducesMotion: reducesMotion)!
                #expect(frame.moves || frame.overlays.isEmpty)
                #expect(viewport.nextFrame(after: time) == (frame.moves ? time : nil))
                return frame.moves ? frame.overlays.first?.scale ?? 1 : nil
            }
        }
        // The first find comes before the view's first frame, which starts its rows over, and still pops.
        for start in [1.0, 5.0] {
            // The next match pops again, from its own first frame. It grows most a third of the way through its
            // 0.22 s and ends with the first frame after, at the display's pace, so only a stall slows it.
            viewport.find("error", matchCase: false, next: true)
            let popped = scales(from: start, refreshes: 27)
            if reducesMotion {
                #expect(popped.allSatisfy { $0 == nil })
            } else {
                #expect(popped[0] == 1 && abs(popped[9]! - 1.18) < 0.001 && popped[26] != nil && popped[27] == nil)
            }
        }
    }
}

@Test func endingFindSelectsTheCurrentMatchAndLeavesTheViewWhereItIs() {
    var viewport = mac(fourErrors())
    viewport.find("error", matchCase: false, next: true)
    viewport.find("error", matchCase: false, next: true)
    let position = viewport.position
    viewport.endFind()
    #expect(viewport.selection == cells(4, 0, 4, 4) && viewport.matches.isEmpty && viewport.position == position)
    // Nothing is current, so find starts again from the last row the canvas shows whole, row 5.
    viewport.find("error", matchCase: false, next: true)
    #expect(currentLine(viewport) == "error c")
}
