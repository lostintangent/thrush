/// The fade of SGR 5 blinking text, as a function of time on the clock a view draws by. Every view follows the same
/// clock, so all blinking text fades out and back in together. A view draws only during the two fades of each cycle
/// and holds its frame in between.
package enum TextBlink {
    /// One cycle is 1.2 seconds, a slow blink of 50 per minute. ECMA-48 allows fewer than 150.
    package static let shown = 0.5, fadeOut = 0.2, hidden = 0.3, fadeIn = 0.2
    package static let period = shown + fadeOut + hidden + fadeIn

    /// The opacity of blinking text shown at `time`.
    package static func opacity(at time: Double) -> Float {
        func ease(_ progress: Double) -> Float {
            let t = min(max(progress, 0), 1)
            return Float(t * t * (3 - 2 * t))
        }
        let phase = time.truncatingRemainder(dividingBy: period)
        if phase < shown { return 1 }
        if phase < shown + fadeOut { return 1 - ease((phase - shown) / fadeOut) }
        if phase < period - fadeIn { return 0 }
        return ease((phase - period + fadeIn) / fadeIn)
    }

    /// `time` itself during a fade, otherwise the start of the next fade.
    package static func nextFade(from time: Double) -> Double {
        let phase = time.truncatingRemainder(dividingBy: period)
        let cycle = time - phase
        if phase < shown { return cycle + shown }
        if phase < shown + fadeOut { return time }
        if phase < period - fadeIn { return cycle + period - fadeIn }
        return time
    }
}
