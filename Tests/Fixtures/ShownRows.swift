import ThrushCore

extension Viewport {
    /// The rows the frame shows, for a check that reads them.
    package var shown: [Terminal.Row] { rowsShown.compactMap { source?.row(atAbsoluteIndex: $0) } }
}
