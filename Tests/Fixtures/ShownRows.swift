import ThrushCore

extension Viewport {
    /// The rows the drawing shows, for a check that reads a viewport it can't change, such as a view's. Taking them
    /// caches them, so it takes them from a copy.
    package var shownRows: [Terminal.Row] {
        var viewport = self
        return viewport.shown
    }
}
