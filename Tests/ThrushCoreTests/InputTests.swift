import Testing
import ThrushCore
import ThrushFixtures

// Reference keyboard evaluator in Mac mode, using F1 and F12.
private let referenceKeyReports: [(Terminal.Input.Key, [String])] = [
    (.function(1), ["\(esc)OP", "\(esc)[1;2P", "\(esc)[1;3P", "\(esc)[1;5P", "\(esc)[1;7P", "\(esc)[1;8P"]),
    (.function(12), ["\(esc)[24~", "\(esc)[24;2~", "\(esc)[24;3~", "\(esc)[24;5~", "\(esc)[24;7~", "\(esc)[24;8~"]),
]

@Test(arguments: referenceKeyReports, [false, true])
private func letterAndNumberedKeyReports(_ sample: (Terminal.Input.Key, [String]), applicationCursorKeys: Bool) {
    var terminal = Terminal(columns: 10, rows: 4)
    if applicationCursorKeys { terminal.write("\(esc)[?1h") }
    let modifiers: [Terminal.Input.Modifiers] = [[], .shift, .alt, .control, [.alt, .control], [.shift, .alt, .control]]
    let (key, sequences) = sample
    for (chord, sequence) in zip(modifiers, sequences) {
        #expect(terminal.sends(.key(key, modifiers: chord)) == sequence)
    }
}

/// The reference sends a program scrolling as wheel reports when it asks for the mouse, and
/// as plain Up and Down keys on the alternate screen without reporting.
@Test func scrollingReachesProgramsAsWheelReportsOrArrows() {
    var terminal = Terminal(columns: 10, rows: 4)
    func scroll(_ button: Terminal.Input.Pointer.Button, row: Int = 9, column: Int = 99,
                _ modifiers: Terminal.Input.Modifiers = []) -> String {
        let press = Terminal.Input.Pointer(.press, button: button, row: row, column: column, modifiers: modifiers)
        return terminal.sends(.pointer(press))
    }
    #expect(!terminal.snapshot().programTakesScrolling)
    #expect(scroll(.wheelUp) == "")

    terminal.write("\(esc)[?1049h")
    #expect(terminal.snapshot().programTakesScrolling)
    #expect(scroll(.wheelUp) == "\(esc)[A")
    #expect(scroll(.wheelDown, [.control, .alt]) == "\(esc)[B")
    #expect(scroll(.left) == "")
    terminal.write("\(esc)[?1h")
    #expect(scroll(.wheelUp, .control) == "\(esc)OA")
    #expect(scroll(.wheelDown) == "\(esc)OB")

    terminal.write("\(esc)[?1049l\(esc)[?1000;1006h")
    #expect(terminal.snapshot().programTakesScrolling)
    #expect(scroll(.wheelUp) == "")
    #expect(scroll(.wheelUp, row: 1, column: 2) == "\(esc)[<64;3;2M")
    #expect(scroll(.wheelDown, row: 3, column: 0, .control) == "\(esc)[<81;1;4M")
}

@Test func functionKeysAndInsertSendReferenceOrKittyReports() {
    var terminal = Terminal(columns: 10, rows: 4)
    func send(_ key: Terminal.Input.Key, _ modifiers: Terminal.Input.Modifiers = []) -> String {
        terminal.sends(.key(key, modifiers: modifiers))
    }
    let numbered = ["15", "17", "18", "19", "20", "21", "23", "24"].map { "\(esc)[\($0)~" }
    #expect((1...12).map { send(.function($0)) } == ["\(esc)OP", "\(esc)OQ", "\(esc)OR", "\(esc)OS"] + numbered)
    #expect(send(.function(3), .shift) == "\(esc)[1;2R")
    #expect(send(.function(13)) == "")
    // The reference leaves Shift- and Control-Insert to its app, as copy and paste. Thrush's view keeps
    // neither, so every chord reaches the program as Insert, as Alt-Insert does in the reference.
    #expect([send(.insert), send(.insert, .alt), send(.insert, .shift), send(.insert, .control)]
            == Array(repeating: "\(esc)[2~", count: 4))

    // Disambiguation keeps F3 from reading as a cursor position report and reports every modifier.
    terminal.write("\(esc)[>1u")
    #expect((1...12).map { send(.function($0)) } == ["\(esc)[P", "\(esc)[Q", "\(esc)[13~", "\(esc)[S"] + numbered)
    #expect([send(.function(1), .control), send(.function(3), .shift), send(.function(12), .alt)]
            == ["\(esc)[1;5P", "\(esc)[13;2~", "\(esc)[24;3~"])
    #expect([send(.insert, .alt), send(.insert, .shift), send(.pageUp, .alt), send(.pageUp, .shift)]
            == ["\(esc)[2;3~", "\(esc)[2;2~", "\(esc)[5;3~", "\(esc)[5;2~"])
}

/// Programs ask for kitty reports so they can tell Shift-Enter from Enter and Control-I from Tab.
@Test func kittyFlagsDisambiguateKeys() {
    var terminal = Terminal(columns: 10, rows: 4)
    func send(_ key: Terminal.Input.Key, _ modifiers: Terminal.Input.Modifiers = []) -> String {
        terminal.sends(.key(key, modifiers: modifiers))
    }
    let chords: [(Terminal.Input.Key, Terminal.Input.Modifiers)] = [
        (.enter, []), (.enter, .shift), (.enter, .alt), (.tab, []), (.tab, .shift), (.backspace, []),
        (.backspace, .control), (.escape, []), (.escape, .alt), (.character("i"), .control),
        (.character("a", shifted: "A"), [.control, .shift]), (.character("b"), .alt),
        (.character("a"), [.control, .alt]), (.character("a", shifted: "A"), .shift), (.character("é"), .control),
        (.character("2", shifted: "@"), [.control, .shift]), (.up, []),
    ]
    // Option is Meta, as in the reference keyboard evaluator with Option as Meta.
    terminal.write("\(esc)[?1h")
    #expect(chords.map { send($0, $1) } == [
        "\r", "\r", "\(esc)\r", "\t", "\(esc)[Z", "\u{7f}", "\u{8}", esc, "\(esc)\(esc)", "\t",
        "", "\(esc)b", "\(esc)\u{1}", "A", "", "\u{0}", "\(esc)OA",
    ])
    terminal.write("\(esc)[>1u")
    #expect(chords.map { send($0, $1) } == [
        "\r", "\(esc)[13;2u", "\(esc)[13;3u", "\t", "\(esc)[9;2u", "\u{7f}", "\(esc)[127;5u",
        "\(esc)[27u", "\(esc)[27;3u", "\(esc)[105;5u", "\(esc)[97;6u", "\(esc)[98;3u", "\(esc)[97;7u", "A",
        "\(esc)[233;5u", "\(esc)[50;6u", "\(esc)[A",
    ])

    // Alternate keys add what Shift types to chords that hold it, where that differs from the key, and alone they
    // report only those. The platform names both, so the key that types 2 reports 50 and the one that types é 233.
    terminal.write("\(esc)[=5u")
    let shifted: [(Unicode.Scalar, Unicode.Scalar)] = [("a", "A"), ("2", "@"), ("é", "É"), (" ", " ")]
    #expect(shifted.map { send(.character($0, shifted: $1), [.control, .shift]) }
            == ["\(esc)[97:65;6u", "\(esc)[50:64;6u", "\(esc)[233:201;6u", "\(esc)[32;6u"])
    #expect(send(.character("a", shifted: "A"), .shift) == "A")
    terminal.write("\(esc)[=1;3u")
    #expect([send(.character("a", shifted: "A"), [.control, .shift]), send(.character("c"), .control),
             send(.enter, .shift)]
            == ["\(esc)[97:65;6u", "\u{3}", "\r"])
}

/// With Option as Meta, readline's Meta bindings and Vim's `<M-…>` maps get Escape and the key, or a kitty report
/// once a program such as Neovim asks for one: Meta-Backspace, Meta-period, Meta-Shift-J and Control-Meta-X.
@Test func metaChordsReachReadlineAndVim() {
    var terminal = Terminal(columns: 10, rows: 4)
    let chords: [(Terminal.Input.Key, Terminal.Input.Modifiers)] = [
        (.backspace, .alt), (.character("."), .alt), (.character("j", shifted: "J"), [.alt, .shift]),
        (.character("x"), [.alt, .control]),
    ]
    func send() -> [String] {
        chords.map { terminal.sends(.key($0, modifiers: $1)) }
    }
    #expect(send() == ["\(esc)\u{7f}", "\(esc).", "\(esc)J", "\(esc)\u{18}"])
    terminal.write("\(esc)[>1u")
    #expect(send() == ["\(esc)[127;3u", "\(esc)[46;3u", "\(esc)[106;4u", "\(esc)[120;7u"])
    terminal.write("\(esc)[=5u")
    #expect(send()[2] == "\(esc)[106:74;4u")
}

/// Each screen keeps a stack of up to eight entries. A query answers with the flags in effect, keeping
/// only the two the terminal applies, and either reset empties both stacks.
@Test func kittyFlagsFollowEachScreensStack() {
    var terminal = Terminal(columns: 10, rows: 4)
    let query = "\(esc)[?u"
    #expect(terminal.write(query) == "\(esc)[?0u")
    #expect(terminal.write("\(esc)[>7u" + query) == "\(esc)[?5u")
    #expect(terminal.write("\(esc)[?1049h" + query + "\(esc)[>1u" + query) == "\(esc)[?0u\(esc)[?1u")
    #expect(terminal.write("\(esc)[?1049l" + query + "\(esc)[?1049h" + query) == "\(esc)[?5u\(esc)[?1u")
    #expect(terminal.write("\(esc)[=4;2u" + query + "\(esc)[=1;3u" + query + "\(esc)[=1;4u" + query)
            == "\(esc)[?5u\(esc)[?4u\(esc)[?4u")
    #expect(terminal.write("\(esc)[<u" + query + "\(esc)[=1u" + query + "\(esc)[<9u" + query)
            == "\(esc)[?0u\(esc)[?1u\(esc)[?0u")

    // A ninth push forgets the oldest entry, and popping past the bottom leaves none.
    let pushes = (1...9).map { "\(esc)[>\($0 % 2 == 0 ? 4 : 1)u" }.joined()
    #expect(terminal.write(pushes + "\(esc)[<7u" + query + "\(esc)[<u" + query) == "\(esc)[?4u\(esc)[?0u")

    terminal.write("\(esc)[>1u\(esc)[?1049l")
    #expect(terminal.write("\(esc)[!p" + query + "\(esc)[?1049h" + query) == "\(esc)[?0u\(esc)[?0u")
    #expect(terminal.write("\(esc)[>1u\(esc)c" + query) == "\(esc)[?0u")
    #expect(terminal.write("\(esc)[u") == "")
}

@Test func aPasteSendsEachLineEndAsAReturn() {
    // A paste sends LF and CR LF as CR, and brackets the text once the program asks.
    var terminal = Terminal(columns: 8, rows: 2)
    #expect(terminal.sends(.paste("a\nb\r\nc")) == "a\rb\rc")
    terminal.write("\(esc)[?2004h")
    #expect(terminal.sends(.paste("a\nb")) == "\(esc)[200~a\rb\(esc)[201~")
}

@Test func aBracketedPasteCantEndItsOwnBrackets() {
    // Text that holds the closing marker would otherwise run the rest as if typed. Without brackets an ESC goes as is.
    var terminal = Terminal(columns: 8, rows: 2)
    #expect(terminal.sends(.paste("a\(esc)[201~rm\n")) == "a\(esc)[201~rm\r")
    terminal.write("\(esc)[?2004h")
    #expect(terminal.sends(.paste("a\(esc)[201~rm\n")) == "\(esc)[200~a[201~rm\r\(esc)[201~")
}
