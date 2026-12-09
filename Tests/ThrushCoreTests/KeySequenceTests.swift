import Testing
import ThrushCore

// Reference keyboard evaluator in Mac mode, using F1 and F12.
private let referenceKeyReports: [(Terminal.Input.Key, [String])] = [
    (.function(1), ["\u{1b}OP", "\u{1b}[1;2P", "\u{1b}[1;3P", "\u{1b}[1;5P", "\u{1b}[1;7P", "\u{1b}[1;8P"]),
    (.function(12), ["\u{1b}[24~", "\u{1b}[24;2~", "\u{1b}[24;3~", "\u{1b}[24;5~", "\u{1b}[24;7~", "\u{1b}[24;8~"]),
]

@Test(arguments: referenceKeyReports, [false, true])
private func letterAndNumberedKeyReports(_ sample: (Terminal.Input.Key, [String]), applicationCursorKeys: Bool) {
    var terminal = Terminal(size: .init(columns: 10, rows: 4))
    if applicationCursorKeys { _ = terminal.write("\u{1b}[?1h".utf8) }
    let modifiers: [Terminal.Input.Modifiers] = [[], .shift, .alt, .control, [.alt, .control], [.shift, .alt, .control]]
    let (key, sequences) = sample
    for (chord, sequence) in zip(modifiers, sequences) {
        #expect(terminal.encode(.key(key, modifiers: chord)) == Array(sequence.utf8))
    }
}

/// The reference sends a program scrolling as wheel reports when it asks for the mouse, and
/// as plain Up and Down keys on the alternate screen without reporting.
@Test func scrollingReachesProgramsAsWheelReportsOrArrows() {
    var terminal = Terminal(size: .init(columns: 10, rows: 4))
    func scroll(_ button: Terminal.Input.Pointer.Button, row: Int = 9, column: Int = 99,
                _ modifiers: Terminal.Input.Modifiers = []) -> String {
        let press = Terminal.Input.Pointer(.press, button: button, row: row, column: column, modifiers: modifiers)
        return String(decoding: terminal.encode(.pointer(press)), as: UTF8.self)
    }
    #expect(!terminal.snapshot().programTakesScrolling)
    #expect(scroll(.wheelUp) == "")

    _ = terminal.write("\u{1b}[?1049h".utf8)
    #expect(terminal.snapshot().programTakesScrolling)
    #expect(scroll(.wheelUp) == "\u{1b}[A")
    #expect(scroll(.wheelDown, [.control, .alt]) == "\u{1b}[B")
    #expect(scroll(.left) == "")
    _ = terminal.write("\u{1b}[?1h".utf8)
    #expect(scroll(.wheelUp, .control) == "\u{1b}OA")
    #expect(scroll(.wheelDown) == "\u{1b}OB")

    _ = terminal.write("\u{1b}[?1049l\u{1b}[?1000;1006h".utf8)
    #expect(terminal.snapshot().programTakesScrolling)
    #expect(scroll(.wheelUp) == "")
    #expect(scroll(.wheelUp, row: 1, column: 2) == "\u{1b}[<64;3;2M")
    #expect(scroll(.wheelDown, row: 3, column: 0, .control) == "\u{1b}[<81;1;4M")
}

@Test func functionKeysAndInsertSendReferenceOrKittyReports() {
    var terminal = Terminal(size: .init(columns: 10, rows: 4))
    func send(_ key: Terminal.Input.Key, _ modifiers: Terminal.Input.Modifiers = []) -> String {
        String(decoding: terminal.encode(.key(key, modifiers: modifiers)), as: UTF8.self)
    }
    let numbered = ["15", "17", "18", "19", "20", "21", "23", "24"].map { "\u{1b}[\($0)~" }
    #expect((1...12).map { send(.function($0)) } == ["\u{1b}OP", "\u{1b}OQ", "\u{1b}OR", "\u{1b}OS"] + numbered)
    #expect(send(.function(3), .shift) == "\u{1b}[1;2R")
    #expect(send(.function(13)) == "")
    // The reference leaves Shift- and Control-Insert to its app, as copy and paste. Thrush's view keeps
    // neither, so every chord reaches the program as Insert, as Alt-Insert does in the reference.
    #expect([send(.insert), send(.insert, .alt), send(.insert, .shift), send(.insert, .control)]
            == Array(repeating: "\u{1b}[2~", count: 4))

    // Disambiguation keeps F3 from reading as a cursor position report and reports every modifier.
    _ = terminal.write(Array("\u{1b}[>1u".utf8))
    #expect((1...12).map { send(.function($0)) } == ["\u{1b}[P", "\u{1b}[Q", "\u{1b}[13~", "\u{1b}[S"] + numbered)
    #expect([send(.function(1), .control), send(.function(3), .shift), send(.function(12), .alt)]
            == ["\u{1b}[1;5P", "\u{1b}[13;2~", "\u{1b}[24;3~"])
    #expect([send(.insert, .alt), send(.insert, .shift), send(.pageUp, .alt), send(.pageUp, .shift)]
            == ["\u{1b}[2;3~", "\u{1b}[2;2~", "\u{1b}[5;3~", "\u{1b}[5;2~"])
}

/// Programs ask for kitty reports so they can tell Shift-Enter from Enter and Control-I from Tab.
@Test func kittyFlagsDisambiguateKeys() {
    var terminal = Terminal(size: .init(columns: 10, rows: 4))
    func send(_ key: Terminal.Input.Key, _ modifiers: Terminal.Input.Modifiers = []) -> String {
        String(decoding: terminal.encode(.key(key, modifiers: modifiers)), as: UTF8.self)
    }
    let chords: [(Terminal.Input.Key, Terminal.Input.Modifiers)] = [
        (.enter, []), (.enter, .shift), (.enter, .alt), (.tab, []), (.tab, .shift), (.backspace, []),
        (.backspace, .control), (.escape, []), (.escape, .alt), (.character("i"), .control),
        (.character("a", shifted: "A"), [.control, .shift]), (.character("b"), .alt),
        (.character("a"), [.control, .alt]), (.character("a", shifted: "A"), .shift), (.character("é"), .control),
        (.character("2", shifted: "@"), [.control, .shift]), (.up, []),
    ]
    // Option is Meta, as in the reference keyboard evaluator with Option as Meta.
    _ = terminal.write(Array("\u{1b}[?1h".utf8))
    #expect(chords.map { send($0, $1) } == [
        "\r", "\r", "\u{1b}\r", "\t", "\u{1b}[Z", "\u{7f}", "\u{8}", "\u{1b}", "\u{1b}\u{1b}", "\t",
        "", "\u{1b}b", "\u{1b}\u{1}", "A", "", "\u{0}", "\u{1b}OA",
    ])
    _ = terminal.write(Array("\u{1b}[>1u".utf8))
    #expect(chords.map { send($0, $1) } == [
        "\r", "\u{1b}[13;2u", "\u{1b}[13;3u", "\t", "\u{1b}[9;2u", "\u{7f}", "\u{1b}[127;5u",
        "\u{1b}[27u", "\u{1b}[27;3u", "\u{1b}[105;5u", "\u{1b}[97;6u", "\u{1b}[98;3u", "\u{1b}[97;7u", "A",
        "\u{1b}[233;5u", "\u{1b}[50;6u", "\u{1b}[A",
    ])

    // Alternate keys add what Shift types to chords that hold it, where that differs from the key, and alone they
    // report only those. The platform names both, so the key that types 2 reports 50 and the one that types é 233.
    _ = terminal.write(Array("\u{1b}[=5u".utf8))
    let shifted: [(Unicode.Scalar, Unicode.Scalar)] = [("a", "A"), ("2", "@"), ("é", "É"), (" ", " ")]
    #expect(shifted.map { send(.character($0, shifted: $1), [.control, .shift]) }
            == ["\u{1b}[97:65;6u", "\u{1b}[50:64;6u", "\u{1b}[233:201;6u", "\u{1b}[32;6u"])
    #expect(send(.character("a", shifted: "A"), .shift) == "A")
    _ = terminal.write(Array("\u{1b}[=1;3u".utf8))
    #expect([send(.character("a", shifted: "A"), [.control, .shift]), send(.character("c"), .control),
             send(.enter, .shift)]
            == ["\u{1b}[97:65;6u", "\u{3}", "\r"])
}

/// With Option as Meta, readline's Meta bindings and Vim's `<M-…>` maps get Escape and the key, or a kitty report
/// once a program such as Neovim asks for one: Meta-Backspace, Meta-period, Meta-Shift-J and Control-Meta-X.
@Test func metaChordsReachReadlineAndVim() {
    var terminal = Terminal(size: .init(columns: 10, rows: 4))
    let chords: [(Terminal.Input.Key, Terminal.Input.Modifiers)] = [
        (.backspace, .alt), (.character("."), .alt), (.character("j", shifted: "J"), [.alt, .shift]),
        (.character("x"), [.alt, .control]),
    ]
    func send() -> [String] {
        chords.map { String(decoding: terminal.encode(.key($0, modifiers: $1)), as: UTF8.self) }
    }
    #expect(send() == ["\u{1b}\u{7f}", "\u{1b}.", "\u{1b}J", "\u{1b}\u{18}"])
    _ = terminal.write(Array("\u{1b}[>1u".utf8))
    #expect(send() == ["\u{1b}[127;3u", "\u{1b}[46;3u", "\u{1b}[106;4u", "\u{1b}[120;7u"])
    _ = terminal.write(Array("\u{1b}[=5u".utf8))
    #expect(send()[2] == "\u{1b}[106:74;4u")
}

/// Each screen keeps a stack of up to eight entries. A query answers with the flags in effect, keeping
/// only the two the terminal applies, and either reset empties both stacks.
@Test func kittyFlagsFollowEachScreensStack() {
    var terminal = Terminal(size: .init(columns: 10, rows: 4))
    func reply(_ text: String) -> String {
        String(decoding: terminal.write(Array(text.utf8)), as: UTF8.self)
    }
    let query = "\u{1b}[?u"
    #expect(reply(query) == "\u{1b}[?0u")
    #expect(reply("\u{1b}[>7u" + query) == "\u{1b}[?5u")
    #expect(reply("\u{1b}[?1049h" + query + "\u{1b}[>1u" + query) == "\u{1b}[?0u\u{1b}[?1u")
    #expect(reply("\u{1b}[?1049l" + query + "\u{1b}[?1049h" + query) == "\u{1b}[?5u\u{1b}[?1u")
    #expect(reply("\u{1b}[=4;2u" + query + "\u{1b}[=1;3u" + query + "\u{1b}[=1;4u" + query)
            == "\u{1b}[?5u\u{1b}[?4u\u{1b}[?4u")
    #expect(reply("\u{1b}[<u" + query + "\u{1b}[=1u" + query + "\u{1b}[<9u" + query)
            == "\u{1b}[?0u\u{1b}[?1u\u{1b}[?0u")

    // A ninth push forgets the oldest entry, and popping past the bottom leaves none.
    let pushes = (1...9).map { "\u{1b}[>\($0 % 2 == 0 ? 4 : 1)u" }.joined()
    #expect(reply(pushes + "\u{1b}[<7u" + query + "\u{1b}[<u" + query) == "\u{1b}[?4u\u{1b}[?0u")

    _ = terminal.write(Array("\u{1b}[>1u\u{1b}[?1049l".utf8))
    #expect(reply("\u{1b}[!p" + query + "\u{1b}[?1049h" + query) == "\u{1b}[?0u\u{1b}[?0u")
    #expect(reply("\u{1b}[>1u\u{1b}c" + query) == "\u{1b}[?0u")
    #expect(reply("\u{1b}[u") == "")
}
