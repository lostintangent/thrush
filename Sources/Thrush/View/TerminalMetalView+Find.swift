import CoreGraphics
import ThrushCore

extension TerminalMetalView {
    /// Finds `query` and makes the next match current, or else the previous, then reveals it below the canvas's top
    /// `barHeight` points, as ``Viewport/findNext(_:matchCase:barHeight:)`` does.
    func find(_ query: String, matchCase: Bool, next: Bool, barHeight: CGFloat = 0) {
        let pixels = Int((barHeight * (metrics?.scale ?? 1)).rounded(.up))
        updateViewport {
            if next { $0.findNext(query, matchCase: matchCase, barHeight: pixels) }
            else { $0.findPrevious(query, matchCase: matchCase, barHeight: pixels) }
        }
        invalidateFrame()
    }

    /// Clears the query and selects the current match.
    func endFind() {
        updateViewport { $0.endFind() }
        invalidateFrame()
    }

    /// The number of matches, and the current match's number counting from the newest, or 0 when none is current.
    var matchCount: (count: Int, current: Int) { (viewport.matches.count, viewport.currentMatchNumber) }

    /// What a find control shows: "2 of 6", or how many matches there are while none is current, or "Not found".
    func matchStatus(query: String) -> String {
        guard !query.isEmpty else { return "" }
        let (count, current) = matchCount
        if count == 0 { return "Not found" }
        return current > 0 ? "\(current) of \(count)" : count == 1 ? "1 match" : "\(count) matches"
    }

    /// Tells VoiceOver the status, and after a step, the line the current match is on too.
    func announceMatches(query: String, stepped: Bool) {
        guard !query.isEmpty else { return }
        let status = matchStatus(query: query)
        guard stepped, let source = viewport.source, let index = viewport.currentMatch else { return announce(status) }
        let line = source.line(through: viewport.matches[index].anchor.row)
        announce("\(status), \(source.text(in: line, spoken: true))")
    }

    /// The selection as a query, which can't hold a line break.
    var findableSelection: String? {
        guard let text = selectedText, !text.isEmpty, !text.contains("\n") else { return nil }
        return text
    }
}

#if os(iOS)
import UIKit

// ⌘F, ⌘G, ⌘⇧G and ⌘E, and the Find items of an app's own menus, reach UIKit's find navigator over the viewport. The
// terminal answers them rather than its input, so they still work on a closed client, where the terminal keeps a
// hardware keyboard's keys once the keyboard goes.
extension TerminalMetalView {
    private static let findCommands = [
        UIKeyCommand(title: "Find", action: #selector(find(_:)), input: "f", modifierFlags: .command),
        UIKeyCommand(title: "Find Next", action: #selector(findNext(_:)), input: "g", modifierFlags: .command),
        UIKeyCommand(title: "Find Previous", action: #selector(findPrevious(_:)), input: "g", modifierFlags: [.command, .shift]),
        UIKeyCommand(title: "Use Selection for Find", action: #selector(useSelectionForFind(_:)), input: "e",
                     modifierFlags: .command),
    ]

    package override var canBecomeFirstResponder: Bool { true }
    package override var keyCommands: [UIKeyCommand]? { Self.findCommands + Self.jumpCommands }
    package override func find(_ sender: Any?) { findNavigator.present() }
    package override func findNext(_ sender: Any?) { findNavigator.step(next: true) }
    package override func findPrevious(_ sender: Any?) { findNavigator.step(next: false) }
    package override func useSelectionForFind(_ sender: Any?) {
        if let query = findableSelection { findNavigator.use(query) }
    }

    package override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(find(_:)), #selector(findNext(_:)), #selector(findPrevious(_:)): viewport.source != nil
        case #selector(useSelectionForFind(_:)): findableSelection != nil
        default: super.canPerformAction(action, withSender: sender)
        }
    }
}
#endif
