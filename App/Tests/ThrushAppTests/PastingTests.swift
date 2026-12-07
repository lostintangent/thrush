import AppKit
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

    @Test(arguments: [nil, "Menlo"]) func theBoxShowsEightWholeLines(fontFamily: String?) throws {
        let box = try #require(Pasting.box(showing: (1...12).map { "line \($0)" }, fontFamily: fontFamily) as? NSBox)
        let text = try #require((box.contentView as? NSScrollView)?.documentView as? NSTextView)
        let lines = try #require(text.textLayoutManager)
        var frames: [CGRect] = []
        lines.enumerateTextLayoutFragments(from: lines.documentRange.location, options: .ensuresLayout) {
            frames.append($0.layoutFragmentFrame.offsetBy(dx: 0, dy: text.textContainerOrigin.y))
            return true
        }
        let shown = text.convert(text.enclosingScrollView!.contentView.bounds, from: text.enclosingScrollView!.contentView)
        #expect(shown.minY <= frames[0].minY && frames[7].maxY <= shown.maxY)
        #expect(frames[8].minY >= shown.maxY)
    }
}
