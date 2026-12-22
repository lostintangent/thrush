import Testing
@testable import ThrushCore
import ThrushFixtures

/// Plays a session in a viewport 40 columns by 8 rows: each step sends its key to the viewport, if any, then shows what
/// the program wrote back. It returns, for each step, the text that fades in the next frame, in its cells with a space
/// between where none draws, and lets each fade play out before the next step.
private func fadingText(_ steps: [(key: Terminal.Input?, echo: String)]) -> [String] {
    var terminal = Terminal(columns: 40, rows: 8)
    var viewport = mac(terminal)
    var time = 0.0
    return steps.map { step in
        if let key = step.key { viewport.prepareForInput(key) }
        terminal.write(step.echo)
        viewport.display(terminal.snapshot())
        let frame = viewport.frame(width: 400, height: 80, theme: .dark, at: time)
        var cells: [Int: String] = [:]
        for quad in frame?.overlays.flatMap(\.quads) ?? [] where quad.material == Material.glyph {
            if case .text(let text, _, _, _, _) = viewport.rows.key(quad.glyph) { cells[Int(quad.x) / 10] = text }
        }
        while viewport.nextFrame(after: time) != nil {
            time += 1.0 / 60
            _ = viewport.frame(width: 400, height: 80, theme: .dark, at: time)
        }
        guard let first = cells.keys.min(), let last = cells.keys.max() else { return "" }
        return (first...last).map { cells[$0] ?? " " }.joined()
    }
}

private let backspace = Terminal.Input.key(.backspace), optionBackspace = Terminal.Input.key(.backspace, modifiers: .alt)
private let controlW = Terminal.Input.key(.character("w"), modifiers: .control)
private let controlU = Terminal.Input.key(.character("u"), modifiers: .control)
private let controlE = Terminal.Input.key(.character("e"), modifiers: .control)

// The echoes in these tests are what each program wrote back to its keys through a pseudoterminal 40 columns by 8 rows:
// bash 5.3, zsh 5.9 with zsh-syntax-highlighting 0.8, Vim 9.1 and Neovim 0.12, each with no configuration of its own.

@Test func whatBashErasesForEachDeleteKeyFadesButNotAMidLineDeleteOrAPasswordPrompt() {
    let faded = fadingText([
        (nil, "\(esc)[?2004hbash-5.3$ "),
        (.text("PS1='$ '\r"), "PS1='$ '\r\n\(esc)[?2004l\r\(esc)[?2004h$ "),
        (.text("echo hello world"), "echo hello world"),
        (.key(.left), "\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}"),
        // Bash deletes the `o` of `hello` and shifts the rest of the line over it, so a space comes under the cursor.
        (backspace, "\u{8}\(esc)[1P"),
        (controlE, "\(esc)[C\(esc)[C\(esc)[C\(esc)[C\(esc)[C\(esc)[C"),
        (backspace, "\u{8}\(esc)[K"),
        (optionBackspace, "\u{8}\u{8}\u{8}\u{8}\(esc)[K"),
        (controlW, "\u{8}\u{8}\u{8}\u{8}\u{8}\(esc)[K"),
        (.text("brave new"), "brave new"),
        (controlU, "\r\(esc)[C\(esc)[C\(esc)[K"),
        // A password prompt echoes nothing, and its Return writes the next prompt after it.
        (.text("read -s -p 'Password: ' p\r"), "read -s -p 'Password: ' p\r\n\(esc)[?2004l\rPassword: "),
        (.text("secret"), ""),
        (backspace, ""),
        (.key(.enter), "\(esc)[?2004h$ "),
    ])
    #expect(faded == ["", "", "", "", "", "", "d", "worl", "hell", "", "echo brave new", "", "", "", ""])
}

@Test func whatZshErasesFadesThroughItsHighlightingButNotAMidLineDelete() {
    let faded = fadingText([
        (nil, "\(esc)[1m\(esc)[7m%\(esc)[27m\(esc)[1m\(esc)[0m" + String(repeating: " ", count: 39)
            + "\r \r\r\(esc)[0m\(esc)[27m\(esc)[24m\(esc)[J% \(esc)[K\(esc)[?2004h"),
        (.text("echo hello world"), "e\u{8}echo hello worl\(esc)[15D\(esc)[32me\(esc)[32mc\(esc)[32mh\(esc)[32mo"
            + "\(esc)[39m\(esc)[11Cd"),
        (.key(.left), "\(esc)[16D\(esc)[39me\(esc)[39mc\(esc)[39mh\(esc)[39mo\(esc)[11C\u{8}\u{8}\u{8}\u{8}"
            + "\(esc)[11D\(esc)[32me\(esc)[32mc\(esc)[32mh\(esc)[32mo\(esc)[39m\(esc)[6C"),
        // Zsh deletes the `o` of `hello` and writes the rest of the line again over it.
        (backspace, "\u{8} world \u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}"),
        (controlE, "\(esc)[6C"),
        (backspace, "\u{8} \u{8}"),
        (optionBackspace, "\u{8}\u{8}\u{8}\u{8}    \u{8}\u{8}\u{8}\u{8}"),
        (controlW, "\u{8}\u{8}\u{8}\u{8}\u{8}    \u{8}\u{8}\u{8}\u{8}"),
        (controlU, "\u{8}\u{8}\u{8}\u{8}\u{8}\(esc)[39m \(esc)[39m \(esc)[39m \(esc)[39m \u{8}\u{8}\u{8}\u{8}"),
        (.text("lss"), "l\u{8}ls\u{8}\u{8}\(esc)[1m\(esc)[31ml\(esc)[1m\(esc)[31ms\(esc)[1m\(esc)[31ms\(esc)[0m\(esc)[39m"),
        // Deleting a letter makes `ls` a command, so zsh draws it again in green as it erases the letter.
        (backspace, "\u{8}\u{8}\u{8}\(esc)[0m\(esc)[32ml\(esc)[0m\(esc)[32ms\(esc)[39m\(esc)[0m\(esc)[39m \u{8}"),
    ])
    #expect(faded == ["", "", "", "", "", "d", "worl", "hell", "echo", "", "s"])
}

@Test func whatVimAndNeovimEraseInInsertModeFadesButNotAMidLineDeleteOrNormalModesBackspace() {
    // Each starts on the alternate screen, which the tests clear.
    let start = "\(esc)[?1049h\(esc)[H\(esc)[2J"
    let vim = fadingText([
        (nil, start),
        (.text("ihello world"), "\(esc)[?25l\(esc)[m\(esc)[8;1H\(esc)[1m-- INSERT --\(esc)[m\(esc)[1;1Hhello world"
            + "\(esc)[?25h"),
        (.key(.left), "\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}"),
        // Vim deletes the `o` of `hello` and writes the rest of the line again over it.
        (backspace, "\(esc)[?25l\u{8} world\(esc)[1;11H\(esc)[K\(esc)[1;5H\(esc)[?25h"),
        (.key(.escape), "\(esc)[8;1H\(esc)[K\(esc)[1;4H\(esc)[?25l\(esc)[8;30H^[\(esc)[1;4H\(esc)[?25h"),
        (.text("A"), "\(esc)[?25l\(esc)[8;30H  \(esc)[1;5H\u{8}\(esc)[?25h\(esc)[?25l\(esc)[8;30HA\(esc)[1;4H"
            + "\(esc)[8;30H \(esc)[1;11H\(esc)[8;1H\(esc)[1m-- INSERT --\(esc)[1;11H\(esc)[?25h"),
        (backspace, "\(esc)[?25l\(esc)[m\(esc)[1;10H\(esc)[K\(esc)[1;10H\(esc)[?25h"),
        (controlW, "\(esc)[?25l\(esc)[1;6H\(esc)[K\(esc)[1;6H\(esc)[?25h"),
        (.key(.escape), "\(esc)[8;1H\(esc)[K\(esc)[1;5H\(esc)[?25l\(esc)[8;30H^[\(esc)[1;5H\(esc)[?25h"),
        // In normal mode, Backspace only moves left.
        (backspace, "\(esc)[?25l\(esc)[8;30H  \(esc)[1;6H\u{8}\(esc)[?25h\(esc)[?25l\(esc)[8;30H~@k\(esc)[1;5H"
            + "\(esc)[8;30H   \(esc)[1;4H\(esc)[?25h"),
    ])
    #expect(vim == ["", "", "", "", "", "", "d", "worl", "", ""])
    let neovim = fadingText([
        (nil, start),
        (.text("ihello world"), "\(esc)[?25l\(esc)[7B\(esc)(B\(esc)[m\(esc)[92m-- INSERT --\(esc)(B\(esc)[m\(esc)[K"
            + "\(esc)[Hhello world\(esc)[7;11H\(esc)(B\(esc)[0;7m[+]         1,12 \(esc)[6 q\(esc)[1;12H\(esc)[?25h"),
        (.key(.left), "\(esc)[?25l\(esc)[7;25H6 \(esc)[1;6H\(esc)[?25h"),
        (backspace, "\(esc)[?25l\u{8}\(esc)(B\(esc)[m world \(esc)[7;25H\(esc)(B\(esc)[0;7m5\(esc)[1;5H\(esc)[?25h"),
        (.key(.escape), "\(esc)[?25l\(esc)(B\(esc)[m\r\(esc)[7B\(esc)[12X\(esc)[7;25H\(esc)(B\(esc)[0;7m4"
            + "\(esc)[2 q\(esc)[1;4H\(esc)[?25h"),
        (.text("A"), "\(esc)[?25l\(esc)[8;30H\(esc)(B\(esc)[mA\(esc)[1;4H\(esc)[?25h\(esc)[?25l\(esc)[8;30H \r"
            + "\(esc)[8;1H\(esc)[92m-- INSERT --\(esc)[7;25H\(esc)(B\(esc)[0;7m11\(esc)[6 q\(esc)[1;11H\(esc)[?25h"),
        (backspace, "\(esc)[?25l\u{8}\(esc)(B\(esc)[m \(esc)[7;26H\(esc)(B\(esc)[0;7m0\(esc)[1;10H\(esc)[?25h"),
        (controlW, "\(esc)[?25l\(esc)(B\(esc)[m\u{8}\u{8}\u{8}\u{8}    \(esc)[7;25H\(esc)(B\(esc)[0;7m6 "
            + "\(esc)[1;6H\(esc)[?25h"),
        (.key(.escape), "\(esc)[?25l\(esc)(B\(esc)[m\r\(esc)[7B\(esc)[12X\(esc)[7;25H\(esc)(B\(esc)[0;7m5"
            + "\(esc)[2 q\(esc)[1;5H\(esc)[?25h"),
        (backspace, "\(esc)[?25l\(esc)[8;30H\(esc)(B\(esc)[m~@k\(esc)[1;5H\(esc)[?25h\(esc)[?25l\(esc)[8;30H   "
            + "\(esc)[7;25H\(esc)(B\(esc)[0;7m4\(esc)[1;4H\(esc)[?25h"),
    ])
    #expect(neovim == vim)
    // A delete in the middle of a line leaves the space that ended it drawn past the new end, since it looks blank.
    // So Ctrl-U at the end erases a space Vim wrote and cells it never wrote, which read the same.
    let leftover = fadingText([
        (nil, start),
        (.text("iecho hello brave "), "\(esc)[?25l\(esc)[m\(esc)[8;1H\(esc)[1m-- INSERT --\(esc)[m\(esc)[1;1H"
            + "echo hello brave \(esc)[?25h"),
        (.key(.left), "\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}"),
        (backspace, "\(esc)[?25l\u{8}brave \u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\(esc)[?25h"),
        (.key(.end), "brave "),
        (controlU, "\(esc)[?25l\(esc)[1;1H\(esc)[K\(esc)[1;1H\(esc)[?25h"),
    ])
    #expect(leftover == ["", "", "", "", "", "echo hellobrave"])
}

@Test func erasedTextFadesOverAnEighthOfASecondEvenWhenTheViewReducesMotionAndOnlyWhileItsCellsStayBlank() {
    // A shell's prompt, as a view draws it before a key goes out.
    func prompt() -> (Terminal, Viewport) {
        let terminal = Terminal(columns: 40, rows: 8, "$ echo hello")
        var viewport = mac(terminal)
        _ = viewport.frame(width: 400, height: 80, theme: .dark)
        return (terminal, viewport)
    }
    for reducesMotion in [false, true] {
        var (terminal, viewport) = prompt()
        viewport.prepareForInput(optionBackspace)
        viewport.display("\u{8}\u{8}\u{8}\u{8}\u{8}\(esc)[K", from: &terminal)
        // The fade plays over the frames at each refresh of a 60 Hz display, which its 0.12 s spans 7 of.
        let opacities = (0...8).map { refresh in
            let time = 3 + Double(refresh) / 60
            let frame = viewport.frame(width: 400, height: 80, theme: .dark, at: time, reducesMotion: reducesMotion)!
            #expect(viewport.nextFrame(after: time) == (frame.overlays.isEmpty ? nil : time) && !frame.moves)
            return frame.overlays.last?.opacity
        }
        #expect(opacities[0] == 1 && opacities[4]! < 0.5 && opacities[7]! < 0.05 && opacities[8] == nil)
    }
    // Holding Backspace fades each letter on its own clock, and a letter typed where one fades shows alone.
    var (terminal, viewport) = prompt()
    func fadingColumns(at time: Double) -> [[Int]] {
        viewport.frame(width: 400, height: 80, theme: .dark, at: time)!.overlays.compactMap { overlay in
            let columns = overlay.quads.filter { $0.material == Material.glyph }.map { Int($0.x) / 10 }
            return columns.isEmpty ? nil : columns
        }
    }
    for refresh in 0..<3 {
        viewport.prepareForInput(backspace)
        viewport.display("\u{8}\(esc)[K", from: &terminal)
        #expect(fadingColumns(at: Double(refresh) / 60) == (9...11).reversed().prefix(refresh + 1).map { [$0] })
    }
    viewport.prepareForInput(.text("p"))
    viewport.display("p", from: &terminal)
    #expect(fadingColumns(at: 3 / 60) == [[11], [10]])
    // A letter typed quickly where a word fades ends only that cell's part.
    (terminal, viewport) = prompt()
    viewport.prepareForInput(optionBackspace)
    viewport.display("\u{8}\u{8}\u{8}\u{8}\u{8}\(esc)[K", from: &terminal)
    #expect(fadingColumns(at: 0) == [[7, 8, 9, 10, 11]])
    viewport.prepareForInput(.text("p"))
    viewport.display("p", from: &terminal)
    #expect(fadingColumns(at: 1 / 60) == [[8, 9, 10, 11]])
}

@Test func aBlockCursorShowsTheLetterErasedUnderItFadingInTheCursorsTextColor() {
    var terminal = Terminal(columns: 40, rows: 8, "$ echo hello")
    var viewport = mac(terminal)
    _ = viewport.frame(width: 400, height: 80, theme: .dark)
    viewport.prepareForInput(backspace)
    viewport.display("\u{8}\(esc)[K", from: &terminal)
    for time in [0, 3 / 60.0] {
        let frame = viewport.frame(width: 400, height: 80, theme: .dark, at: time)!
        // The cursor draws as an overlay that stays opaque, and the letter fades over it.
        #expect(frame.cursor == nil && frame.overlays.count == 2)
        let (cursor, letter) = (frame.overlays[0], frame.overlays[1])
        #expect(cursor.opacity == 1 && cursor.quads.map(\.paint) == [Paint.cursor])
        #expect(letter.quads.contains { $0.material == Material.glyph && $0.paint == Paint.cursorForeground })
        #expect(time == 0 ? letter.opacity == 1 : letter.opacity < 1)
    }
    let unfocused = viewport.frame(width: 400, height: 80, theme: .dark, focused: false, at: 4 / 60.0)!
    #expect(unfocused.cursor != nil && unfocused.overlays.count == 1)
    var time = 5 / 60.0
    while viewport.nextFrame(after: time) != nil {
        time += 1 / 60
        _ = viewport.frame(width: 400, height: 80, theme: .dark, at: time)
    }
    let after = viewport.frame(width: 400, height: 80, theme: .dark, at: time)!
    #expect(after.cursor != nil && after.overlays.isEmpty)
}
