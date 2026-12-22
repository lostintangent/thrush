import Testing
import ThrushCore
import ThrushFixtures
private func copy(_ base64: String, selections: String = "c") -> String { "\(esc)]52;\(selections);\(base64)\u{07}" }

@Test func aCopyReachesTheAppAtEverySplit() {
    // "héllo 🙂" in base64, named by each kind of selection a program uses.
    for selections in ["c", "", "p", "s0"] {
        let bytes = Array(copy("aMOpbGxvIPCfmYI=", selections: selections).utf8)
        for split in 0...bytes.count {
            var terminal = Terminal(columns: 8, rows: 2)
            #expect(terminal.write(bytes.prefix(split)).isEmpty)
            var events = terminal.events
            #expect(terminal.write(bytes.dropFirst(split)).isEmpty)
            events.append(terminal.events)
            #expect(events.copiedText == "héllo 🙂", "\(selections), byte split \(split)")
        }
    }
}

@Test func onlyTextCopies() {
    var terminal = Terminal(columns: 8, rows: 2, copy("b25l") + copy("dHdvIQ"))
    #expect(terminal.events.copiedText == "two!")

    // A read goes unanswered, and text that's empty or isn't base64 copies nothing.
    #expect(terminal.write(copy("?") + copy("") + copy("dH*v") + "\(esc)]52;dHdv\u{07}").isEmpty)
    #expect(terminal.events.copiedText == nil)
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

@Test func capabilitiesReportOnlyHowToCopy() {
    var terminal = Terminal(columns: 8, rows: 2)
    // Only the hex letter is read in either case. A control byte doesn't fold into a digit.
    let answer = terminal.write("\(esc)P+q4d73;544e;5 \r;4D73;\u{14}d73\(esc)\\")
    #expect(answer == "\(esc)P1+r4d73=1B5D35323B25703125733B257032257307\(esc)\\"
        + "\(esc)P1+r4D73=1B5D35323B25703125733B257032257307\(esc)\\")

    #expect(terminal.write("\(esc)P+q\(esc)\\\(esc)P+q544e\(esc)\\").isEmpty)
}
