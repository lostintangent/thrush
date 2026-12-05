import CoreGraphics
import ThrushCore

extension TerminalMetalView {
    /// Finds `query` and makes the next match current, one older, or else the previous, one newer, then reveals it
    /// below the canvas's top `barHeight` points, as ``Viewport/findNext(_:matchCase:barHeight:)`` does.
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
    var matchCount: (count: Int, current: Int) {
        let count = viewport.matches.count
        return (count, viewport.currentMatch.map { count - $0 } ?? 0)
    }

    /// What a find control shows: "2 of 6", or how many matches there are while none is current, or "Not found".
    func matchStatus(query: String) -> String {
        guard !query.isEmpty else { return "" }
        let (count, current) = matchCount
        if count == 0 { return "Not found" }
        return current > 0 ? "\(current) of \(count)" : count == 1 ? "1 match" : "\(count) matches"
    }

    /// The text of the line the current match is on, as VoiceOver reads it.
    var currentMatchLine: String? {
        guard let source = viewport.source, let index = viewport.currentMatch else { return nil }
        let rows = source.logicalRows(containing: viewport.matches[index].anchorRow)
        return source.text(in: Selection(anchorRow: rows.lowerBound, anchorColumn: 0, headRow: rows.upperBound,
                                         headColumn: source.size.columns - 1), spoken: true)
    }
}
