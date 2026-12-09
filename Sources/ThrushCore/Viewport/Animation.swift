extension Viewport {
    /// A change that plays once, over `duration` seconds of the frames that show it, from the first frame after it
    /// starts, so that frame always shows its beginning. Once it has played, nothing asks for another frame, and the
    /// view goes idle.
    package struct Animation {
        /// The most one frame moves an animation on from the frame before it. That's longer than the slowest refresh
        /// a view draws an animation at, so only a stall is cut short, such as UIKit holding the main thread while
        /// find's bar shows, and the animation goes on from where the screen last showed it.
        static let longestStep = 0.05

        package let duration: Double
        /// Whether it's playing, from when it starts until a frame finds it over.
        package private(set) var isPlaying = false
        /// How many seconds it has played.
        private var played = 0.0
        /// When the frame that last played it showed, or nil until a frame begins it.
        private var shown: Double?

        package init(duration: Double) { self.duration = duration }

        /// Plays it from the next frame, from its beginning again if it's playing.
        package mutating func start() { (isPlaying, played, shown) = (true, 0, nil) }

        package mutating func stop() { isPlaying = false }

        /// How far it has played in a frame at `time`, from 0 up to 1, or nil when it isn't playing. Out of line, so
        /// the animations a frame plays share one copy.
        @inline(never)
        package mutating func progress(at time: Double) -> Double? {
            guard isPlaying else { return nil }
            if let shown { played += min(max(time - shown, 0), Self.longestStep) }
            shown = time
            guard played < duration else {
                stop()
                return nil
            }
            return played / duration
        }
    }
}
