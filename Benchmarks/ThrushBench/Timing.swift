import Foundation

/// How long one action of a workload took over its measured passes, and the instructions it retired.
struct Timing: Encodable {
    let passes: Int
    let p50Nanoseconds: UInt64
    let p95Nanoseconds: UInt64
    let totalNanoseconds: UInt64
    /// On average over the pass that retired fewest. Absent where the workload doesn't count them, or the processor
    /// or, as on Linux, the system doesn't.
    let instructions: UInt64?

    init(_ passes: some Collection<Pass>) {
        self.passes = passes.count
        let sorted = passes.flatMap(\.times).sorted()
        p50Nanoseconds = sorted[(sorted.count * 50 - 1) / 100]
        p95Nanoseconds = sorted[(sorted.count * 95 - 1) / 100]
        totalNanoseconds = sorted.reduce(0, +)
        instructions = passes.compactMap { pass in pass.instructions.map { $0 / UInt64(pass.times.count) } }.min()
    }

    /// Runs `body` `warmups` times to warm up, then times it over `passes`.
    init(warmups: Int, passes: Int, _ body: (inout Pass) throws -> Void) rethrows {
        self.init(try (0..<(warmups + passes)).map { _ in
            var pass = Pass()
            try body(&pass)
            return pass
        }.dropFirst(warmups))
    }

    /// The rate at which passes of `bytes` each went through.
    func mebibytesPerSecond(_ bytes: Int) -> Double {
        ThrushBench.mebibytesPerSecond(bytes * passes, in: totalNanoseconds)
    }

    /// Fails unless the action fits one frame at 120 Hz.
    func checkFitsAFrame(_ action: String) throws {
        guard p95Nanoseconds <= 1_000_000_000 / 120 else {
            throw BenchmarkError("\(action) took \(Double(p95Nanoseconds) / 1e6) ms at p95, over one 120 Hz frame of 8.333 ms.")
        }
    }
}

/// One pass through a workload: how long each action it timed took, and the instructions it counted.
struct Pass {
    private(set) var times: [UInt64] = []
    private(set) var instructions: UInt64?

    /// Times one action.
    mutating func time<Result>(_ action: () throws -> Result) rethrows -> Result {
        let start = DispatchTime.now().uptimeNanoseconds
        let result = try action()
        times.append(DispatchTime.now().uptimeNanoseconds - start)
        return result
    }

    /// Counts the instructions `actions` retire. Each count adds about 6,000 of its own, so a workload of quick
    /// actions counts a whole pass.
    mutating func count<Result>(_ actions: (inout Self) throws -> Result) rethrows -> Result {
        let before = instructionsRetired()
        let result = try actions(&self)
        if let before, let after = instructionsRetired() { instructions = (instructions ?? 0) + after - before }
        return result
    }

    /// Times one action and counts its instructions.
    mutating func measure<Result>(_ action: () throws -> Result) rethrows -> Result {
        try count { try $0.time(action) }
    }
}

private func instructionsRetired() -> UInt64? {
    #if os(macOS)
    var usage = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &usage) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    return result == 0 && usage.ri_instructions > 0 ? usage.ri_instructions : nil
    #else
    return nil
    #endif
}

func mebibytesPerSecond(_ bytes: Int, in nanoseconds: UInt64) -> Double {
    Double(bytes) * 1e9 / Double(nanoseconds) / 1_048_576
}
