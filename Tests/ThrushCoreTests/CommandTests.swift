import Testing
@testable import ThrushCore
import ThrushFixtures

private extension Viewport {
    /// ⌘↑, or ⌘↓ unless `older`, with Reduce Motion: a jump to where the command lands. Returns whether it moved.
    @discardableResult
    mutating func jump(older: Bool, barHeight: Int = 0) -> Bool {
        guard let target = landOnCommand(older: older, barHeight: barHeight) else { return false }
        scroll(to: target)
        land()
        return true
    }
}

/// A shell marking its commands as zsh's and bash's integrations do, at 20 × 4. `ls` prints two lines, `false` fails
/// and prints nothing, and `printf hi` leaves the cursor after its output, so the next prompt starts a fresh line.
/// Then `seq 6` prints six lines, and the last prompt waits for the next command. The prompts start on rows 0, 3, 4,
/// 6 and 13.
private func commandSession(historyLimit: Int = 1_000) -> Terminal {
    let a = "\(esc)]133;A\u{7}", c = "\(esc)]133;C\u{7}"
    func d(_ status: Int) -> String { "\(esc)]133;D;\(status)\u{7}" }
    var terminal = Terminal(columns: 20, rows: 4, historyLimit: historyLimit)
    terminal.write("\(a)$ ls\r\n\(c)one\r\ntwo\r\n\(d(0))\(a)$ false\r\n\(c)\(d(1))\(a)$ printf hi\r\n\(c)hi\(d(0))"
        + "\(a)$ seq 6\r\n\(c)1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n\(d(0))\(a)$ ")
    return terminal
}

/// Cells 10 px square, with 12 px of padding at the left, as on a Mac, where the command bar fits.
private let padded = GridMetrics(scale: 1, pointSize: 10, lineHeight: 1, padding: (0, 0, 0, 12), advance: 10, ascent: 8,
                                 xHeight: 5, ascender: 7)

/// A Mac's viewport onto `terminal` with room for the command bar.
private func barred(_ terminal: Terminal) -> Viewport {
    var viewport = Viewport()
    viewport.layout(height: terminal.size.rows * 10, metrics: padded, inset: 0)
    viewport.display(terminal.snapshot())
    return viewport
}

@Test func commandsAreStopsAndEachFinishedCommandsOutputSelectsWhole() {
    let terminal = commandSession()
    var viewport = mac(terminal)
    #expect(viewport.canvasLines == ["4", "5", "6", "$ "])

    var stops: [String] = []
    while viewport.jump(older: true) { stops.append(viewport.canvasLines[0]) }
    #expect(stops == ["$ seq 6", "$ printf hi", "$ false", "$ ls"])
    stops = []
    while viewport.jump(older: false) { stops.append(viewport.canvasLines[0]) }
    // The last command is on the screen, which rests at the latest.
    #expect(stops == ["$ false", "$ printf hi", "$ seq 6", "4"] && viewport.isAtLatest)

    func output(at point: (x: Double, y: Double)) -> String? {
        viewport.output(at: point).map { viewport.terminal?.text(in: $0) ?? "" }
    }
    #expect(output(at: at(1, 0)) == "1\n2\n3\n4\n5\n6")
    // The last command hasn't finished.
    #expect(output(at: at(3, 0)) == nil)
    viewport.jump(older: true)
    viewport.jump(older: true)
    #expect(viewport.canvasLines == ["$ printf hi", "hi", "$ seq 6", "1"])
    #expect(output(at: at(1, 5)) == "hi")
    // `false` printed nothing.
    viewport.jump(older: true)
    #expect(output(at: at(0, 0)) == nil)
    viewport.jump(older: true)
    #expect(output(at: at(2, 19)) == "one\ntwo")
    #expect(terminal.row(atAbsoluteIndex: 0).mark == .prompt(status: 0))
    #expect(terminal.row(atAbsoluteIndex: 3).mark == .prompt(status: 1))
}

@Test func theNextCommandPastTheLastIsTheLatest() {
    // A command still printing, read from its prompt, has no prompt below it yet.
    var terminal = Terminal(columns: 20, rows: 4,
                            "\(esc)]133;A\u{7}$ seq 9\r\n\(esc)]133;C\u{7}1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n7\r\n8\r\n9")
    var viewport = mac(terminal)
    var moved = viewport.jump(older: true)
    #expect(moved && viewport.canvasLines[0] == "$ seq 9")
    moved = viewport.jump(older: false)
    #expect(moved && viewport.isAtLatest && viewport.canvasLines == ["6", "7", "8", "9"])
    moved = viewport.jump(older: false)
    #expect(!moved)

    // A shell that marks no commands leaves nothing to move between.
    terminal = Terminal(columns: 20, rows: 4)
    terminal.write("1\r\n2\r\n3\r\n4\r\n5\r\n6")
    viewport = mac(terminal)
    viewport.scroll(by: -20)
    moved = viewport.jump(older: false)
    #expect(!moved && !viewport.isAtLatest)
}

@Test func eachCommandStartsAndEndsOnceAsItsWriteReports() {
    let a = "\(esc)]133;A\u{7}", c = "\(esc)]133;C\u{7}"
    var terminal = Terminal(columns: 20, rows: 4,
                            "\(a)$ make\r\n\(c)\(c)building\r\n\(esc)]133;D;2\u{7}\(esc)]133;D;0\u{7}\(a)$ ")
    #expect(terminal.events.commands == [.start, .end(status: 2)])
    terminal.write("quiet")
    #expect(terminal.events.commands.isEmpty)

    // A build that clears the screen still runs, and ends once, at its exit, in a later write.
    terminal.write("sleep 60\r\n\(c)\(esc)[H\(esc)[2J")
    #expect(terminal.events.commands == [.start])
    terminal.write("\(esc)]133;D;23\u{7}\(a)$ ls\r\n\(c)")
    #expect(terminal.events.commands == [.end(status: 23), .start])

    // A prompt ends a command whose D never came, and a D with no number ends one with no status.
    terminal.write("^C\r\n\(a)$ true\r\n\(c)\(esc)]133;D\u{7}\(a)$ odd\r\n\(c)\(esc)]133;D;1x\u{7}")
    #expect(terminal.events.commands == [.end(status: nil), .start, .end(status: nil), .start, .end(status: nil)])
}

@Test func aCommandsEndAndItsPromptReadOneStatus() {
    // Leading zeros don't change a status, one past the largest saturates, and a field that isn't a number is no
    // status, which leaves the prompt without one. ⌃C's 130 isn't a failure.
    let statuses: [(field: String, status: Int32?, failed: Bool)] =
        [("00", 0, false), ("0130", 130, false), ("x", nil, false), ("99999999999", .max, true)]
    for (field, status, failed) in statuses {
        let terminal = Terminal(columns: 20, rows: 4,
                                "\(esc)]133;A\u{7}$ run\r\n\(esc)]133;C\u{7}\(esc)]133;D;\(field)\u{7}")
        #expect(terminal.events.commands == [.start, .end(status: status)], "\(field)")
        #expect(terminal.row(atAbsoluteIndex: 0).mark == .prompt(status: status), "\(field)")
        #expect(terminal.row(atAbsoluteIndex: 0).mark?.failed == failed, "\(field)")
    }
}

@Test func theLastCommandsGiveTheirOutputAndStatusOldestFirstAsAResumedTerminalDoes() {
    let a = "\(esc)]133;A\u{7}", c = "\(esc)]133;C\u{7}"
    func d(_ status: Int) -> String { "\(esc)]133;D;\(status)\u{7}" }
    func command(_ output: String, _ status: Int32?, running: Bool = false) -> TerminalCommand {
        TerminalCommand(output: output, status: status, isRunning: running)
    }
    var terminal = commandSession()
    let session = [command("one\ntwo", 0), command("", 1), command("hi", 0), command("1\n2\n3\n4\n5\n6", 0)]
    // The prompt the shell waits at isn't a command, nor is one left with an empty line, whose D comes with none
    // running.
    terminal.write("\r\n\(d(0))\(a)$ ")
    #expect(terminal.commands(last: 9) == session)
    #expect(terminal.commands(last: 2) == Array(session.suffix(2)) && terminal.commands(last: 0).isEmpty)

    // A command reads as ended between its D and the next prompt, as ⌃C ends one, with 130.
    terminal.write("sleep 9\r\n\(c)^C\r\n\(d(130))")
    #expect(terminal.commands(last: 1) == [command("^C", 130)])
    // A wrapped line reads as one, and a running command's output runs to its last text.
    terminal.write("\(a)$ echo\r\n\(c)abcdefghijklmnopqrstuvwxy\r\n\(d(2))\(a)$ make\r\n\(c)building\r\n")
    let latest = [command("^C", 130), command("abcdefghijklmnopqrstuvwxy", 2), command("building", nil, running: true)]
    #expect(terminal.commands(last: 3) == latest)
    // The normal screen's commands read the same while the alternate screen shows.
    terminal.write("\(esc)[?1049h\(esc)[Hvim")
    #expect(terminal.commands(last: 9) == session + latest)
    #expect(Terminal(resuming: terminal).commands(last: 9) == session + latest)
}

@Test func aCommandThatClearsTheScreenGivesTheOutputAfterTheClearAndItsStatus() {
    let a = "\(esc)]133;A\u{7}", c = "\(esc)]133;C\u{7}", d = "\(esc)]133;D;0\u{7}"
    // Homebrew's `clear`, the system's, which erases history first, and jest's, which erases before it homes.
    let clears = ["\(esc)[H\(esc)[2J\(esc)[3J", "\(esc)[3J\(esc)[H\(esc)[2J", "\(esc)[2J\(esc)[3J\(esc)[H"]
    // The prompt is on the screen when the clear comes, or output has scrolled it into history.
    for (clear, before) in clears.flatMap({ clear in ["", "1\r\n2\r\n3\r\n4\r\n"].map { (clear, $0) } }) {
        var terminal = commandSession()
        terminal.write("clear; echo cleared\r\n\(c)\(before)\(clear)cleared\r\n")
        let running = [TerminalCommand(output: "cleared", status: nil, isRunning: true)]
        #expect(terminal.commands(last: 1) == running && Terminal(resuming: terminal).commands(last: 1) == running)
        terminal.write("\(d)\(a)$ ")
        let ended = [TerminalCommand(output: "cleared", status: 0, isRunning: false)]
        #expect(terminal.commands(last: 1) == ended && Terminal(resuming: terminal).commands(last: 1) == ended)
        // ⌘↑ stops at it, and Select Output takes what it printed.
        #expect(terminal.command(from: 0, older: true) == 0)
        #expect(terminal.output(around: 0).map { terminal.text(in: $0) } == "cleared")
    }
}

@Test func aShellWaitsAtItsPromptOnlyOnceItMarksItsCommandsAsAResumedTerminalSays() {
    let a = "\(esc)]133;A\u{7}", c = "\(esc)]133;C\u{7}", d = "\(esc)]133;D;0\u{7}"
    /// Whether `terminal` waits at its prompt, and whether a terminal its replay resumes does.
    func waits(_ terminal: Terminal) -> [Bool] { [terminal.isAtPrompt, Terminal(resuming: terminal).isAtPrompt] }

    // bash 3.2 marks only its prompts, so it never says it waits at one, which keeps `sleep 100` from looking done.
    var bash = Terminal(columns: 20, rows: 4, "\(a)$ ")
    #expect(waits(bash) == [false, false])
    bash.write("sleep 100\r\n")
    #expect(waits(bash) == [false, false])

    // zsh and bash 4.4 end a command before their first prompt, though none ran. The replay's D says so again, and
    // adds no command and ends none.
    var zsh = Terminal(columns: 20, rows: 4, "\(d)\(a)$ ")
    let resumed = Terminal(resuming: zsh)
    #expect(waits(zsh) == [true, true] && zsh.events.commands.isEmpty)
    #expect(resumed.events.commands.isEmpty && resumed.commands(last: 9).isEmpty)
    // Not while a command runs, nor between its end and the next prompt.
    zsh.write("sleep 100\r\n\(c)")
    #expect(waits(zsh) == [false, false])
    zsh.write("^C\r\n\(d)")
    #expect(waits(zsh) == [false, false])
    zsh.write("\(a)$ ")
    #expect(waits(zsh) == [true, true])
    // A new shell hasn't shown it marks its commands, though the last one did.
    zsh.startNewShell(at: zsh.size)
    zsh.write("\(a)$ ")
    #expect(!zsh.isAtPrompt)

    // fish 4 ends only a command it ran, so it waits at a prompt from its first command's end.
    var fish = Terminal(columns: 20, rows: 4, "\(esc)]133;A;click_events=1\u{7}$ ")
    #expect(waits(fish) == [false, false])
    fish.write("true\r\n\(c)\(d)\(esc)]133;A;click_events=1\u{7}$ ")
    #expect(waits(fish) == [true, true])
}

@Test func aCommandWhosePromptHistoryDroppedIsGoneWhole() {
    // `seq 6`'s prompt has gone, with some of its output.
    let terminal = commandSession(historyLimit: 2)
    #expect(terminal.row(atAbsoluteIndex: 0).text == "2" && terminal.commands(last: 9).isEmpty)
}

@Test func aPointInTheLeadingPaddingFindsTheFinishedCommandBesideIt() {
    var viewport = barred(commandSession())
    func commands(x: Double = 6) -> [Int?] { (0..<4).map { viewport.command(at: (x, Double($0 * 10 + 5)))?.lowerBound } }
    // At the latest, `seq 6`'s output, then the prompt waiting for the next command, which has no bar to click.
    #expect(commands() == [6, 6, 6, nil])
    // Only the padding finds one.
    #expect(commands(x: 0) == [6, 6, 6, nil] && commands(x: 11.9) == [6, 6, 6, nil])
    #expect(commands(x: 12) == [nil, nil, nil, nil] && commands(x: -1) == [nil, nil, nil, nil])
    // The bar runs the height of the command, so a point beside any of its rows finds it.
    viewport.scroll(by: -70)
    #expect(viewport.canvasLines == ["$ false", "$ printf hi", "hi", "$ seq 6"] && commands() == [3, 4, 4, 6])

    // Padding too narrow for the bar finds none, and neither does a full-screen program.
    var narrow = Viewport()
    narrow.layout(height: 40, metrics: GridMetrics(scale: 1, pointSize: 10, lineHeight: 1, padding: (0, 0, 0, 6),
                                                   advance: 10, ascent: 8, xHeight: 5, ascender: 7), inset: 0)
    narrow.display(commandSession().snapshot())
    #expect(narrow.command(at: (3, 5)) == nil)
    var terminal = commandSession()
    viewport.display("\(esc)[?1049h", from: &terminal)
    #expect(commands() == [nil, nil, nil, nil])
}

@Test func aClickOnACommandsBarSelectsItsOutputAndADragSelectsText() {
    var viewport = barred(commandSession())
    viewport.scroll(by: -70)
    func click(_ point: (x: Double, y: Double), modifiers: Terminal.Input.Modifiers = [],
               finger: Bool = false) -> Viewport.PointerOutcome {
        _ = viewport.press(.left, clicks: 1, modifiers: modifiers, linkModifier: false, at: point)
        return viewport.release(.left, modifiers: modifiers, linkModifier: false, at: point, finger: finger)
    }
    // No bar shows under a finger, so its tap there only focuses.
    guard case .click = click((6, 25), finger: true) else { Issue.record("A tap on the bar is a click"); return }
    #expect(viewport.selection == nil)
    // Beside `hi`, which `printf hi` printed.
    guard case .select = click((6, 25)) else { Issue.record("A click on the bar selects"); return }
    #expect(selectedText(viewport) == "hi")
    // `false` printed nothing, so its click selects nothing, and a click with a modifier selects no output.
    guard case .click = click((6, 5)) else { Issue.record("A click that selects nothing is a click"); return }
    #expect(viewport.selection == nil)
    _ = click((6, 25), modifiers: .alt)
    #expect(viewport.selection == nil)
    // A press that drags selects text as it always does, from the first cell beside the bar.
    _ = viewport.press(.left, clicks: 1, modifiers: [], linkModifier: false, at: (6, 15))
    _ = viewport.drag(.left, modifiers: [], at: (95, 25))
    _ = viewport.release(.left, modifiers: [], linkModifier: false, at: (95, 25))
    #expect(selectedText(viewport) == "$ printf hi\nhi")
}

/// zsh at 10 × 3 with one row of history, after `1` to `3`. Its prompt `$ ` ends with B, and `abc界defghij` wraps onto a
/// second row, so it scrolls the screen and history drops a row. The cursor is after `j`.
private func commandLine() -> Terminal {
    let terminal = Terminal(columns: 10, rows: 3, historyLimit: 1,
                            "1\r\n2\r\n3\r\n\(esc)]133;A\u{7}$ \(esc)]133;B\u{7}abc界defghij")
    return terminal
}

@Test func aClickOnTheCommandLineWalksTheShellsCursorThereByCharacter() {
    var terminal = commandLine()
    #expect(terminal.commandLineStart == .init(row: 2, column: 2) && terminal.history.count == 1)
    var viewport = mac(terminal)
    #expect(viewport.canvasLines == ["3", "$ abc界def", "ghij"])
    func click(_ row: Int, _ column: Int) -> String {
        _ = viewport.press(1, at(row, column))
        return named(viewport.release(at(row, column)))
    }
    // From after `j`, to `b`, to either half of `界`, which is one character, and to `h` on the row the line wraps onto.
    #expect([click(1, 3), click(1, 5), click(1, 6), click(2, 1)] == ["left 10", "left 8", "left 8", "left 3"])
    // The prompt, the row above it and the cursor's own cell aren't on the walk, and past the text is its end.
    #expect([click(1, 1), click(0, 5), click(2, 4), click(2, 8)] == ["click", "click", "click", "click"])
    viewport.display("\(esc)[2;3H", from: &terminal)
    #expect([click(1, 9), click(2, 8)] == ["right 6", "right 11"])

    // A right prompt the shell moved to rather than printed toward isn't part of the text.
    terminal = Terminal(columns: 10, rows: 1)
    terminal.write("\(esc)]133;A\u{7}$ \(esc)]133;B\u{7}ab\(esc)[9Grp\(esc)[3G")
    viewport = mac(terminal)
    #expect([click(0, 6), click(0, 9)] == ["right 2", "right 2"])
}

@Test func aClickWalksTheCursorOnlyAtAPromptThatWaitsForAPlainClick() {
    var terminal = commandLine()
    var viewport = mac(terminal)
    func click(_ row: Int, _ column: Int, clicks: Int = 1, modifiers: Terminal.Input.Modifiers = [],
               drag: Bool = false) -> String {
        _ = viewport.press(clicks, at(row, column), modifiers: modifiers)
        if drag { _ = viewport.drag(at(row, column + 1)) }
        return named(viewport.release(at(row, column + (drag ? 1 : 0)), modifiers: modifiers))
    }
    #expect(click(1, 3) == "left 10")
    #expect([click(1, 3, clicks: 2), click(1, 3, modifiers: .alt), click(1, 3, drag: true)] == ["none", "none", "none"])
    // The program tracks the pointer, so it hears the click.
    viewport.display("\(esc)[?1000h", from: &terminal)
    _ = viewport.press(1, at(1, 3))
    #expect(named(viewport.release(at(1, 3))) == "report")
    viewport.display("\(esc)[?1000l", from: &terminal)
    viewport.programListens = false
    #expect(click(1, 3) == "click")
    viewport.programListens = true
    // A continuation line is a new logical line, which the shell's cursor is on.
    var continued = terminal
    viewport.display("\r\n> x", from: &continued)
    #expect(click(0, 3) == "click")
    // The command runs, and then a full-screen program shows.
    for output in ["\r\n\(esc)]133;C\u{7}", "\(esc)]133;C\u{7}\(esc)]133;B\u{7}", "\(esc)[?1049h\(esc)]133;B\u{7}"] {
        var ran = terminal
        ran.write(output)
        #expect(ran.commandLineStart == nil)
    }
    var full = terminal
    full.write("\(esc)[?1049h")
    #expect(full.commandLineStart == nil)
    full.write("\(esc)[?1049l")
    #expect(full.commandLineStart == .init(row: 2, column: 2))
    // A new prompt, a resize and a reset forget the command line until the shell marks it again.
    for forget in ["\(esc)]133;A\u{7}", "\(esc)c"] {
        var next = terminal
        next.write(forget)
        #expect(next.commandLineStart == nil)
    }
    terminal.resize(to: .init(columns: 12, rows: 3))
    #expect(terminal.commandLineStart == nil)
}

/// A resumed terminal walks the cursor as the live one does, from a command line that starts at the pending wrap too,
/// and after a prompt that marks only its end, as a bash `PS1` can.
@Test func aResumedTerminalWalksTheShellsCursorAsALiveOneDoes() {
    let a = "\(esc)]133;A\u{7}", b = "\(esc)]133;B\u{7}"
    let cases: [(Terminal.Size, String, String)] = [
        (.init(columns: 10, rows: 3), "1\r\n2\r\n3\r\n\(a)$ \(b)abc界defghij", "\(esc)[2;3H"),
        (.init(columns: 4, rows: 3), "\(a)$ ab\(b)", "cd\u{8}"),
        (.init(columns: 10, rows: 3), "$ \(b)echo hi", "\u{8}"),
    ]
    func walks(_ terminal: Terminal) -> [String] {
        let viewport = mac(terminal)
        return (0..<terminal.size.rows).flatMap { row in
            (0..<terminal.size.columns).map { column in
                viewport.arrows(to: at(row, column)).map { "\($0.key) \($0.count)" } ?? "-"
            }
        }
    }
    for (size, prefix, suffix) in cases {
        var original = Terminal(size: size, historyLimit: 1)
        original.write(prefix)
        var resumed = Terminal(size: size, historyLimit: 1)
        _ = resumed.write(original.replay())
        original.write(suffix)
        resumed.write(suffix)
        #expect(walks(original).contains { $0 != "-" } && walks(resumed) == walks(original))
    }
}

/// fish 4 asks on its prompt's mark to hear a click on its command line, and moves its cursor to the press the click
/// sends, as its recording shows. A resumed terminal sends the same, and a click above the prompt or while a command
/// runs stays the person's.
@Test func aClickOnFishsCommandLineSendsThePressFishMovesItsCursorTo() throws {
    let fixture = try Recording.load(named: "fish-click")
    let click = try #require(fixture.events.firstIndex { $0.name == "Click on world" && !$0.input.isEmpty })
    var live = Terminal(columns: fixture.columns, rows: fixture.rows)
    for event in fixture.events[..<click] { _ = live.write(event.bytes) }
    var resumed = Terminal(size: live.size), running = live
    _ = resumed.write(live.replay())
    running.write("\r\n\(esc)]133;C\u{7}")
    func sends(_ terminal: Terminal, _ row: Int, _ column: Int) -> String? {
        var viewport = mac(terminal)
        _ = viewport.press(1, at(row, column))
        return sent(viewport.release(at(row, column)), to: terminal)
    }
    // `w` in `echo world`, at the second prompt, and `one` above it, which the first command printed.
    let press = String(decoding: fixture.events[click].input, as: UTF8.self)
    #expect(sends(live, 2, 13) == press && sends(resumed, 2, 13) == press)
    #expect(sends(live, 1, 0) == nil && sends(running, 2, 13) == nil)
}

@Test func aJumpLandsBelowTheStripAndGoesOnFromWhereAScrollIsHeaded() {
    var viewport = mac(commandSession())
    // The strip covers the canvas's top 15 px, so a prompt lands at 15 px, below it.
    #expect(viewport.landOnCommand(older: true, barHeight: 15) == 45 && viewport.landedCommand?.prompt == 6)
    // A press during the scroll goes on from where it was headed, while the view is still at the latest.
    #expect(viewport.landOnCommand(older: true, barHeight: 15) == 25 && viewport.landedCommand?.prompt == 4)
    #expect(viewport.landOnCommand(older: false, barHeight: 15) == 45 && viewport.landedCommand?.prompt == 6)
    #expect(viewport.isAtLatest)
    // The waiting prompt is the last command, and it lands on the latest.
    #expect(viewport.landOnCommand(older: false, barHeight: 15) == 100 && viewport.landedCommand?.prompt == 13)
    #expect(viewport.landOnCommand(older: false, barHeight: 15) == nil)
    // A scroll that rests a pixel from where a jump sent it, as a browser's whole CSS pixels leave it, is still there.
    for (position, older, target) in [(44, false, 100), (46, true, 25)] {
        viewport.beginScroll()
        viewport.scroll(to: position)
        viewport.land()
        #expect(viewport.position == position && viewport.landOnCommand(older: older, barHeight: 15) == target)
    }
}

@Test func aScrollHeadedForTheLatestLandsThereWhileOutputArrivesUnlessItStopsShort() {
    // History is full, so each new row drops the oldest and the latest stays 10 rows down.
    var terminal = Terminal(columns: 20, rows: 4, historyLimit: 10)
    terminal.write((0..<20).map { "row \($0)" }.joined(separator: "\r\n"))
    var viewport = mac(terminal)
    viewport.scroll(by: -60)
    #expect(viewport.head(for: 96) == 100 && viewport.head(for: 94) == 94 && viewport.head(for: 100) == 100)
    viewport.scroll(to: 80)
    viewport.display("\r\nrow 20\r\nrow 21", from: &terminal)
    // The rows it was headed for moved up two, where a glide that was already on its way stops.
    #expect(viewport.position == 60)
    viewport.scroll(to: 80)
    viewport.land()
    #expect(viewport.position == 100 && !viewport.isScrolling)

    // One that a touch stops short ends where it is, and so does one a person takes over.
    for takesOver in [false, true] {
        viewport.scroll(by: -60)
        _ = viewport.head(for: 100)
        if takesOver { viewport.beginScroll() }
        viewport.scroll(to: takesOver ? 94 : 70)
        viewport.land()
        #expect(viewport.position == (takesOver ? 94 : 70) && !viewport.isScrolling)
    }
}

@Test func selectOutputTakesTheCommandAtTheTopOrTheLastFinishedAtTheLatest() {
    var viewport = mac(commandSession())
    func output(barHeight: Int = 0) -> String? {
        viewport.output(barHeight: barHeight).map { viewport.terminal?.text(in: $0) ?? "" }
    }
    #expect(output() == "1\n2\n3\n4\n5\n6")
    viewport.scroll(by: -75)
    #expect(viewport.canvasLines[0] == "two" && output() == "one\ntwo")
    // Below a strip that covers what shows of `two`, the command at the top is `false`, which printed nothing.
    #expect(output(barHeight: 5) == nil)
    // Below one that covers `$ false` as well, it's `printf hi`.
    #expect(output(barHeight: 15) == "hi")
}

@Test func theHoveredAndLandedCommandsFollowTheirPromptsAsHistoryDropsRows() {
    // History is full, so each new row drops the oldest.
    var terminal = commandSession(historyLimit: 10)
    var viewport = barred(terminal)
    #expect(viewport.hoverCommand(at: (6, 5)) && viewport.landOnCommand(older: true) != nil)
    #expect(viewport.hoveredCommand?.rows.lowerBound == 6 && viewport.landedCommand?.prompt == 6)
    viewport.display("ls\r\n", from: &terminal)
    #expect(terminal.row(atAbsoluteIndex: 5).text == "$ seq 6")
    #expect(viewport.hoveredCommand?.rows.lowerBound == 5 && viewport.landedCommand?.prompt == 5)
    viewport.display("\r\n\r\n\r\n\r\n\r\n\r\n", from: &terminal)
    #expect(viewport.hoveredCommand == nil && viewport.landedCommand == nil)
}

@Test func theHoveredCommandKeepsItsRowsUntilTheScreenRewritesItsMarks() {
    var terminal = commandSession()
    var viewport = barred(terminal)
    // Beside `4` at the latest, `seq 6` runs from its prompt in history through `6` on the screen.
    #expect(viewport.hoverCommand(at: (6, 5)) && viewport.hoveredCommand?.rows == 6...12)
    // Typing at the waiting prompt leaves its mark, so the bar stays.
    viewport.display("ls", from: &terminal)
    #expect(viewport.hoveredCommand?.rows == 6...12 && viewport.command(at: (6, 25)) == 6...12)
    // ⌃L erases the screen and draws the prompt again at the top, so `seq 6` now ends above it.
    viewport.display("\(esc)[H\(esc)[2J$ ", from: &terminal)
    #expect(viewport.hoveredCommand?.rows == 6...9)
    // A full-screen program has no commands, so the bar goes.
    viewport.display("\(esc)[?1049h", from: &terminal)
    #expect(viewport.hoveredCommand == nil)
}

@Test func aCommandsBarIsGoneOnceItHasFadedOut() {
    var viewport = barred(commandSession())
    func settle() {
        for refresh in 0..<120 { _ = viewport.frame(width: 212, height: 40, theme: .dark, at: Double(refresh) / 60) }
    }
    #expect(viewport.hoverCommand(at: (6, 5)) && viewport.landOnCommand(older: true) == 60)
    settle()
    // The pointer is still there, and the landing's second is over.
    #expect(viewport.hoveredCommand?.rows.lowerBound == 6 && viewport.landedCommand == nil)
    #expect(!viewport.hoverCommand(at: (20, 5)) && viewport.hoveredCommand?.left == true)
    settle()
    #expect(viewport.hoveredCommand == nil)
}
