/// The web pages on the shell's computer that programs print, such as a dev server's `http://localhost:5173/`, so an
/// app can offer to open them, newest first and each once.
///
/// It reads the screen after output, and takes the ``Terminal/Link/localAddress`` of each URL `LinkFinder` finds in
/// a row that changed since its last read, and of each program's link there. Lower rows print later, so they come
/// first. An address stays listed after it leaves the screen, until newer ones push it out, and printing it again
/// brings it to the front.
package struct LocalAddresses {
    package private(set) var addresses: [String] = []
    package static let limit = 8
    private var finder = LinkFinder()
    /// The terminal's generation at the last read, which a read that follows no change skips.
    private var generation: UInt64?
    /// The newest generation of a row on the screen at the last read. Any row that changes after it takes a newer
    /// one, while a row that comes back unchanged, as the normal screen's do when a program leaves the alternate
    /// screen, keeps the one it had.
    private var newestRow: UInt64 = 0

    package init() {}

    /// Lists the addresses in the screen's rows that changed since the last read.
    package mutating func read(_ terminal: Terminal) {
        guard terminal.generation != generation else { return }
        generation = terminal.generation
        let top = terminal.rowCount - terminal.size.rows
        let rows = (0..<terminal.size.rows).map { terminal.row(atAbsoluteIndex: top + $0) }
        let read = newestRow
        newestRow = max(read, rows.lazy.map { $0.generation }.max() ?? 0)
        guard newestRow > read else { return }

        var printed: [(row: Int, column: Int, address: String)] = []
        for url in finder.find(in: terminal, top: top, count: rows.count)
        where url.runs.contains(where: { rows[$0.row].generation > read }) {
            guard let address = url.link.localAddress else { continue }
            printed.append((url.runs[0].row, url.runs[0].columns.lowerBound, address))
        }
        for (y, row) in rows.enumerated() where row.generation > read && row.styles.contains(where: { $0.link != 0 }) {
            var link: UInt32 = 0
            for x in 0..<row.trimmedLength {
                let style = row.style(of: row.stored(at: x), at: x)
                guard style.link != link else { continue }
                link = style.link
                if let address = terminal.link(for: style)?.localAddress { printed.append((y, x, address)) }
            }
        }
        for (_, _, address) in printed.sorted(by: { ($0.row, $0.column) < ($1.row, $1.column) }) {
            addresses.removeAll { $0.utf8.elementsEqual(address.utf8) }
            addresses.insert(address, at: 0)
        }
        if addresses.count > Self.limit { addresses.removeLast(addresses.count - Self.limit) }
    }
}
