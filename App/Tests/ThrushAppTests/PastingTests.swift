import Testing
@testable import ThrushApp

@MainActor struct PastingTests {
    @Test func theSheetCountsLinesAsATerminalTakesThemAndShowsWhatWouldBeHidden() {
        #expect(Pasting.lines(of: "a\r\nb\rc\nd") == ["a", "b", "c", "d"])
        #expect(Pasting.lines(of: "echo \u{1b}[1mhi\u{7f}\tthere\n") == ["echo \u{241b}[1mhi\u{2421}\tthere"])
        #expect(Pasting.title(pasting: "ls\r\n", into: "bash") == "Paste into bash and press Return?")
        #expect(Pasting.title(pasting: "ls\n\n", into: "bash") == "Paste 2 lines into bash?")
        #expect(Pasting.title(pasting: "cd site\npnpm install", into: "node") == "Paste 2 lines into node?")
    }
}
