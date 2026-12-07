// OSC 9;4 lets a long task, such as a build, report how far it has come, for an app to show on a tab or in the
// Dock. cargo and coding agents send it, as do the terminals of Windows. It's one of ConEmu's OSC 9 commands, and
// Thrush performs no other. OSC 9 with text that doesn't start with a number posts a notification instead.

/// How far a program says a long task has come, which it reports with OSC 9;4.
public struct TerminalProgress: Equatable, Sendable {
    public enum State: Sendable {
        /// The task is running, `percent` of the way through.
        case normal
        /// The task failed, `percent` of the way through.
        case error
        /// The task is running without a measure of how far, so `percent` is 0.
        case indeterminate
        /// The task is paused, `percent` of the way through.
        case paused
    }

    public var state: State
    /// From 0 to 100.
    public var percent: Int

    public init(state: State, percent: Int) {
        self.state = state
        self.percent = percent
    }
}

extension Terminal {
    /// The progress after an OSC 9 payload, `4 ; state ; percent`, or `progress` itself when the payload isn't one.
    ///
    /// State 0 removes the progress, 1 sets a normal one, 2 an error, 3 an indeterminate one and 4 a paused one. A
    /// percent over 100 counts as 100. Without one, a normal progress is at 0, and an error or a paused one stays
    /// where the last progress was. Any other state, a percent that isn't a number or a field after it changes
    /// nothing.
    static func progress(_ payload: [UInt8], after progress: TerminalProgress?) -> TerminalProgress? {
        // `4;` and a state's digit, then the end or `;` and the percent's digits, if any.
        guard payload.count >= 3, payload[0] == UInt8(ascii: "4"), payload[1] == UInt8(ascii: ";"),
              (UInt8(ascii: "0")...UInt8(ascii: "4")).contains(payload[2]),
              payload.count == 3 || payload[3] == UInt8(ascii: ";") else { return progress }
        var percent: Int?
        for byte in payload.dropFirst(4) {
            guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) else { return progress }
            percent = min(100, (percent ?? 0) * 10 + Int(byte - UInt8(ascii: "0")))
        }
        switch payload[2] {
        case UInt8(ascii: "0"): return nil
        case UInt8(ascii: "1"): return TerminalProgress(state: .normal, percent: percent ?? 0)
        case UInt8(ascii: "2"): return TerminalProgress(state: .error, percent: percent ?? progress?.percent ?? 0)
        case UInt8(ascii: "3"): return TerminalProgress(state: .indeterminate, percent: 0)
        default: return TerminalProgress(state: .paused, percent: percent ?? progress?.percent ?? 0)
        }
    }
}

extension TerminalProgress.State {
    /// The state's number in OSC 9;4.
    package var number: Int {
        switch self {
        case .normal: 1
        case .error: 2
        case .indeterminate: 3
        case .paused: 4
        }
    }
}
