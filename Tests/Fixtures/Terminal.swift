import ThrushCore

/// The character that begins an escape sequence.
package let esc = "\u{1b}"

extension Terminal {
    /// A terminal that a program has written `output` to.
    package init(columns: Int, rows: Int, historyLimit: Int = 1_000, _ output: String = "") {
        self.init(size: .init(columns: columns, rows: rows), historyLimit: historyLimit)
        write(output)
    }

    /// A client's terminal as it resumes, which a replay of `original` rebuilds.
    package init(resuming original: Terminal) {
        self.init(size: original.size)
        _ = write(original.replay())
    }

    /// Writes a program's output, and returns the terminal's reply to it.
    @discardableResult package mutating func write(_ output: String) -> String {
        String(decoding: write(output.utf8), as: UTF8.self)
    }

    /// What the terminal sends a program for `input`.
    package func sends(_ input: Input) -> String { String(decoding: encode(input), as: UTF8.self) }
}
