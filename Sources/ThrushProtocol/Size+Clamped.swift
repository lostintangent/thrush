import ThrushCore

extension Terminal.Size {
    /// A size both ends of the protocol accept, from 2 through 2,048 columns and 1 through 2,048 rows.
    package static func clamped(columns: Int, rows: Int) -> Self {
        Self(columns: min(max(columns, 2), 2048), rows: min(max(rows, 1), 2048))
    }

    var clamped: Self { .clamped(columns: columns, rows: rows) }
}
