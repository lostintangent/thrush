import Dispatch
import ThrushCore
import ThrushFixtures

struct ResizeTiming: Encodable {
    let from: BenchmarkGrid
    let requested: BenchmarkGrid
    let to: BenchmarkGrid
    let alternate: Bool
    let historyRowsBefore: Int
    let normalHistoryRowsBefore: Int
    let timing: Timing

    /// A person resizes the window while zsh waits at its two-line prompt, marked redraw=1, below 1,000 rows of
    /// build output in history, through the grids the recordings resize to. After each resize zsh moves up by the
    /// rows its prompt took at the old width and draws the prompt whole, untimed, and it must land on those rows.
    static func atPrompt() throws -> [ResizeTiming] {
        let warmups = 3, measured = 25
        let output = (1...1_100).map {
            "compiling Sources/ThrushCore/File\($0).swift" + String(repeating: " ok", count: $0 % 40)
        }
        let path = "~/Desktop/thrush/Sources/ThrushCore on main via swift 6.2", command = "% swift build"
        let prompt = path + "\r\n" + command
        let session = Array((output.joined(separator: "\r\n") + "\r\n\u{1b}]133;A;redraw=1\u{7}" + prompt).utf8)
        let grids: [BenchmarkGrid] = [.portrait, .landscape, .desktop]
        var samples = [[UInt64]](repeating: [], count: grids.count), starts: [(BenchmarkGrid, Int)] = []
        for pass in 0..<(warmups + measured) {
            var terminal = Terminal(size: BenchmarkGrid.desktop.size)
            guard terminal.write(session).isEmpty, terminal.history.count == 1_000 else {
                throw BenchmarkError("The build at a zsh prompt must fill 1000 history rows without a reply.")
            }
            starts = []
            for (index, grid) in grids.enumerated() {
                let from = BenchmarkGrid(columns: terminal.size.columns, rows: terminal.size.rows)
                starts.append((from, terminal.history.count))
                let start = DispatchTime.now().uptimeNanoseconds
                terminal.resize(to: grid.size)
                if pass >= warmups { samples[index].append(DispatchTime.now().uptimeNanoseconds - start) }
                let above = (path.count + from.columns - 1) / from.columns
                _ = terminal.write(Array("\r\u{1b}[\(above)A\u{1b}[J\(prompt)".utf8))
                let rows = terminal.rows.map(\.text), last = terminal.cursorRow
                let drawn = stride(from: 0, to: path.count, by: grid.columns).map {
                    String(path.dropFirst($0).prefix(grid.columns))
                } + [command]
                guard last >= drawn.count, Array(rows[(last + 1 - drawn.count)...last]) == drawn,
                      rows[last - drawn.count].hasSuffix(" ok"), rows.filter({ $0 == command }).count == 1 else {
                    throw BenchmarkError("zsh's prompt at \(grid) must draw again once, below the build's output.")
                }
            }
        }
        let resizes = zip(grids, zip(starts, samples)).map { grid, measurement in
            ResizeTiming(from: measurement.0.0, requested: grid, to: grid, alternate: false,
                         historyRowsBefore: measurement.0.1, normalHistoryRowsBefore: measurement.0.1,
                         timing: Timing(measurement.1))
        }
        let frame = HeadlessRecording.displayIntervalNanoseconds
        if let slow = resizes.first(where: { $0.timing.p95Nanoseconds > frame }) {
            let p95 = (Double(slow.timing.p95Nanoseconds) / 1e3).rounded() / 1e3
            throw BenchmarkError("A zsh prompt resized \(slow.from) → \(slow.to) in \(p95) ms at p95, "
                                 + "over one 120 Hz frame of 8.333 ms.")
        }
        return resizes
    }
}

struct HeadlessRecording: Encodable {
    /// The recorded clients timed as workloads. Recordings of single functions and input encodings play back in the tests.
    static let names = ["shell-log", "vim-swift-dark", "vim-swift-light", "shell-workflow", "vim-resume",
                        "codex-session", "claude-emoji"]
    static let displayIntervalNanoseconds: UInt64 = 1_000_000_000 / 120

    let name: String
    let fixtureSHA256: String?
    let requestedGrid: BenchmarkGrid
    let initialGrid: BenchmarkGrid
    let measuredPasses: Int
    let referenceCheckpointsPerPass: Int
    let receivedBytes: Int
    let appliedBytes: Int
    let replyBytes: Int
    let encodedInputBytes: Int
    let receiveMiBPerSecond: Double
    let receiveSamples = WriteRate.samples
    let receivePassesPerSample: Int
    let chunkTime: Timing
    let fixturePeakBytesInOneSecond: Int
    let fixturePeakMultiple: Double
    let queueByteLimit = BurstQueue.byteLimit
    let queueSlotLimit = BurstQueue.slotLimit
    let maximumQueuedBytes: Int
    let maximumQueuedSlots: Int
    let queuedBytesAfterDrain: Int
    let burstDrain: Timing
    let resizes: [ResizeTiming]
    let paletteChangesPerPass: Int
    let paletteChangeTime: Timing?

    static func measure(_ fixture: Recording, named name: String) throws -> HeadlessRecording {
        let measured = 25
        let bytesPerPass = fixture.events.reduce(0) { $0 + $1.bytes.count }
        let repliesPerPass = fixture.events.reduce(0) { $0 + $1.reply.count }
        let paletteChanges = fixture.events.filter { $0.palette != nil }.count
        let checkpoints = fixture.events.filter { $0.checkpoint != nil }.count
        guard bytesPerPass > 0, checkpoints > 0 else { throw BenchmarkError("Empty recording \(name).") }
        // The one-second peak reads offsets in order.
        if let event = zip(fixture.events, fixture.events.dropFirst()).first(where: {
            $0.offsetMicroseconds > $1.offsetMicroseconds
        })?.1 {
            throw BenchmarkError("\(name)'s offsets go backwards at \(event.name), \(event.offsetMicroseconds) µs.")
        }

        // Use the same bounded feeder for reference verification and timings. Full-grid
        // comparisons run once before measurement and can walk 1,000 rows of history.
        let reference = try run(fixture, checkReference: true)
        let runs = try (0..<measured).map { _ in try run(fixture, checkReference: false) }
        let samples = runs.flatMap(\.chunks)
        for run in runs {
            guard run.appliedBytes == bytesPerPass, run.receivedBytes == bytesPerPass,
                  run.replyBytes == repliesPerPass, run.encodedInputBytes == reference.encodedInputBytes,
                  run.paletteChangeTimes.count == paletteChanges,
                  run.maximumQueuedBytes <= BurstQueue.byteLimit, run.maximumQueuedSlots <= BurstQueue.slotLimit,
                  run.queuedBytesAfterDrain == 0 else { throw BenchmarkError("Incomplete pass of \(name).") }
        }

        let resizes = reference.resizes.enumerated().map { index, measurement in
            let timing = Timing(runs.map { $0.resizes[index].duration })
            return ResizeTiming(from: measurement.from, requested: measurement.requested,
                                to: measurement.to, alternate: measurement.alternate,
                                historyRowsBefore: measurement.historyRows,
                                normalHistoryRowsBefore: measurement.normalHistoryRows, timing: timing)
        }
        if let slow = resizes.first(where: { $0.timing.p95Nanoseconds > displayIntervalNanoseconds }) {
            let p95 = (Double(slow.timing.p95Nanoseconds) / 1e3).rounded() / 1e3
            throw BenchmarkError("\(name) resized \(slow.from) → \(slow.to) in \(p95) ms at p95, over one 120 Hz frame of 8.333 ms.")
        }
        let applied = runs.reduce(0) { $0 + $1.appliedBytes }
        let paletteTimes = runs.flatMap(\.paletteChangeTimes)
        let throughput = WriteRate(size: .init(columns: fixture.columns, rows: fixture.rows), spans: spans(of: fixture))
        let rate = throughput.mebibytesPerSecond
        let peak = peakBytesInOneSecond(fixture.events.map { ($0.offsetMicroseconds, $0.bytes.count) })
        let multiple = rate * 1_048_576 / Double(peak)
        guard multiple >= 2 else {
            throw BenchmarkError("\(name) sustained \((multiple * 100).rounded() / 100)× its recorded peak of \(peak) bytes a second, under the 2× budget.")
        }
        return HeadlessRecording(
            name: name, fixtureSHA256: fixture.sha256,
            requestedGrid: .init(columns: fixture.columns, rows: fixture.rows), initialGrid: reference.initialGrid,
            measuredPasses: measured,
            referenceCheckpointsPerPass: checkpoints,
            receivedBytes: runs.reduce(0) { $0 + $1.receivedBytes }, appliedBytes: applied,
            replyBytes: runs.reduce(0) { $0 + $1.replyBytes },
            encodedInputBytes: runs.reduce(0) { $0 + $1.encodedInputBytes },
            receiveMiBPerSecond: rate, receivePassesPerSample: throughput.passesPerSample,
            chunkTime: Timing(samples), fixturePeakBytesInOneSecond: peak,
            fixturePeakMultiple: multiple,
            maximumQueuedBytes: runs.map(\.maximumQueuedBytes).max()!,
            maximumQueuedSlots: runs.map(\.maximumQueuedSlots).max()!,
            queuedBytesAfterDrain: reference.queuedBytesAfterDrain, burstDrain: Timing(runs.map(\.drain)),
            resizes: resizes, paletteChangesPerPass: paletteChanges,
            paletteChangeTime: paletteTimes.isEmpty ? nil : Timing(paletteTimes)
        )
    }

    private struct Pass {
        let initialGrid: BenchmarkGrid
        var receivedBytes = 0, appliedBytes = 0, replyBytes = 0, encodedInputBytes = 0
        var maximumQueuedBytes = 0, maximumQueuedSlots = 0, queuedBytesAfterDrain = 0
        var drain: UInt64 = 0
        var chunks = [UInt64]()
        var paletteChangeTimes = [UInt64]()
        var resizes: [(from: BenchmarkGrid, requested: BenchmarkGrid, to: BenchmarkGrid, alternate: Bool,
                       historyRows: Int, normalHistoryRows: Int, duration: UInt64)] = []
    }

    private static func run(_ fixture: Recording, checkReference: Bool) throws -> Pass {
        var terminal = Terminal(size: .init(columns: fixture.columns, rows: fixture.rows))
        var result = Pass(initialGrid: .init(columns: terminal.size.columns, rows: terminal.size.rows))
        var queue = BurstQueue()
        var reply = [UInt8]()
        let start = DispatchTime.now().uptimeNanoseconds
        while queue.fill(from: fixture.events) {
            result.receivedBytes += queue.bytes
            result.maximumQueuedBytes = max(result.maximumQueuedBytes, queue.bytes)
            result.maximumQueuedSlots = max(result.maximumQueuedSlots, queue.items.count)
            var pending = queue.bytes
            for item in queue.items {
                let event = fixture.events[item.event]
                if item.range.lowerBound == 0 { event.applyReady(to: &terminal) }
                if item.range.lowerBound == 0, let palette = event.palette {
                    let start = DispatchTime.now().uptimeNanoseconds
                    terminal.palette = palette
                    result.paletteChangeTimes.append(DispatchTime.now().uptimeNanoseconds - start)
                }
                if item.range.lowerBound == 0, let resize = event.resize {
                    guard event.checkpoint != nil else { throw BenchmarkError("Missing resize checkpoint at \(event.name).") }
                    let from = BenchmarkGrid(columns: terminal.size.columns, rows: terminal.size.rows)
                    let requested = BenchmarkGrid(columns: resize.columns, rows: resize.rows)
                    let (history, normalHistory) = (terminal.history.count, terminal.normalHistory.count)
                    let alternate = terminal.isAlternate
                    guard history == event.historyRowsBefore, normalHistory == event.normalHistoryRowsBefore else {
                        throw BenchmarkError("Pre-resize history differs from the reference at \(event.name).")
                    }
                    let start = DispatchTime.now().uptimeNanoseconds
                    terminal.resize(to: requested.size)
                    let elapsed = DispatchTime.now().uptimeNanoseconds - start
                    let to = BenchmarkGrid(columns: terminal.size.columns, rows: terminal.size.rows)
                    result.resizes.append((from, requested, to, alternate, history, normalHistory, elapsed))
                }
                if !item.range.isEmpty {
                    let bytes = event.bytes[item.range]
                    let start = DispatchTime.now().uptimeNanoseconds
                    let response = terminal.write(bytes)
                    result.chunks.append(DispatchTime.now().uptimeNanoseconds - start)
                    reply += response
                    pending -= bytes.count
                    result.appliedBytes += bytes.count
                }
                if item.range.upperBound == event.bytes.count {
                    guard reply == event.reply else {
                        throw BenchmarkError("\(event.name) reply in \(fixture.name): expected "
                                             + "\(Checkpoint.printable(event.reply)), got \(Checkpoint.printable(reply))")
                    }
                    result.replyBytes += reply.count
                    reply.removeAll(keepingCapacity: true)
                    if let encoded = event.encodedInput(using: terminal) {
                        guard encoded == event.input else {
                            throw BenchmarkError("\(event.name) input in \(fixture.name): expected "
                                                 + "\(Checkpoint.printable(event.input)), got \(Checkpoint.printable(encoded))")
                        }
                        result.encodedInputBytes += encoded.count
                    }
                    if checkReference { try event.verify(terminal) }
                }
            }
            guard pending == 0 else { throw BenchmarkError("Undrained output batch.") }
            result.queuedBytesAfterDrain = pending
        }
        result.drain = DispatchTime.now().uptimeNanoseconds - start
        return result
    }

    /// The queue's chunks, split wherever a client restart, palette change or resize changes the terminal.
    private static func spans(of fixture: Recording) -> [WriteRate.Span] {
        var spans = [WriteRate.Span()]
        var queue = BurstQueue()
        while queue.fill(from: fixture.events) {
            for item in queue.items {
                let event = fixture.events[item.event]
                if item.range.lowerBound == 0,
                   event.lifecycle?.type == .ready || event.palette != nil || event.resize != nil {
                    spans.append(.init(change: { terminal in
                        event.applyReady(to: &terminal)
                        if let palette = event.palette { terminal.palette = palette }
                        if let resize = event.resize {
                            terminal.resize(to: .init(columns: resize.columns, rows: resize.rows))
                        }
                    }))
                }
                if !item.range.isEmpty { spans[spans.count - 1].chunks.append(event.bytes[item.range]) }
            }
        }
        return spans
    }
}

func peakBytesInOneSecond(_ samples: [(time: Int, bytes: Int)]) -> Int {
    var earliest = 0, bytes = 0, peak = 0
    for sample in samples {
        bytes += sample.bytes
        while sample.time - samples[earliest].time >= 1_000_000 {
            bytes -= samples[earliest].bytes
            earliest += 1
        }
        peak = max(peak, bytes)
    }
    return peak
}

/// All recording events arrive in one burst. Pull a bounded batch, drain it in
/// order, and only then resume reading. A single large frame can span batches.
private struct BurstQueue {
    static let byteLimit = 8 * 1024
    static let slotLimit = 16

    var items: [(event: Int, range: Range<Int>)] = []
    var bytes = 0
    private var eventIndex = 0
    private var offset = 0

    mutating func fill(from events: [Recording.Event]) -> Bool {
        items.removeAll(keepingCapacity: true)
        bytes = 0
        while eventIndex < events.count, items.count < Self.slotLimit, bytes < Self.byteLimit {
            let count = events[eventIndex].bytes.count
            let free = Self.byteLimit - bytes
            if bytes > 0 && count - offset > free { break }
            let end = offset + min(count - offset, free)
            items.append((eventIndex, offset..<end))
            bytes += end - offset
            offset = end
            if offset == count {
                eventIndex += 1
                offset = 0
            }
        }
        return !items.isEmpty
    }
}
