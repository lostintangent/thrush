import Foundation
import ThrushFixtures

struct Timing: Encodable {
    let p50Nanoseconds: UInt64
    let p95Nanoseconds: UInt64

    init(_ samples: [UInt64]) {
        let sorted = samples.sorted()
        p50Nanoseconds = sorted[(sorted.count * 50 - 1) / 100]
        p95Nanoseconds = sorted[(sorted.count * 95 - 1) / 100]
    }
}

/// The instructions this process has retired, or nil where the processor doesn't count them or, as on Linux, the
/// system doesn't report them.
func instructionsRetired() -> UInt64? {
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

struct HeadlessReport: Encodable {
    let schemaVersion = 1
    let buildConfiguration = "release"
    let recordedAt = Date()
    let referenceRefreshHz = 120
    let referenceIntervalNanoseconds = HeadlessRecording.displayIntervalNanoseconds
    let environment: Environment
    let bulk: [BulkText]
    let largeCopy: LargeCopy
    let bellsAndNotifications: BellsAndNotifications
    let pointerShapes: PointerShapes
    let imageUpload: ImageUpload
    let recordings: [HeadlessRecording]
    let promptResizes: [ResizeTiming]
    let shellTransitions: ShellTransitions
    let replays: [ReplayTiming]
    let drawings: [DrawingTiming]
    let drags: [DragTiming]
    let accessibleText: AccessibleTextTiming
    let finds: [FindTiming]
    let backspace: BackspaceTiming
    let commands: CommandTiming
    let localAddresses: [LocalAddressTiming]

    init(environment: Environment) throws {
        self.environment = environment
        bulk = try BulkText.measure()
        largeCopy = try LargeCopy.measure()
        bellsAndNotifications = try BellsAndNotifications.measure()
        pointerShapes = try PointerShapes.measure()
        imageUpload = try ImageUpload.measure()
        recordings = try HeadlessRecording.names.map { name in
            try HeadlessRecording.measure(Recording.load(named: name), named: name)
        }
        let destinations: [BenchmarkGrid] = [.portrait, .landscape, .desktop]
        guard let log = recordings.first(where: { $0.name == "shell-log" }),
              let vim = recordings.first(where: { $0.name == "vim-resume" }),
              log.resizes.filter({ !$0.alternate }).allSatisfy({ $0.normalHistoryRowsBefore == 1_000 }),
              log.resizes.first(where: \.alternate)?.normalHistoryRowsBefore == 1_000,
              log.resizes.filter({ !$0.alternate }).map(\.to) == destinations,
              vim.resizes.filter(\.alternate).map(\.to) == destinations else {
            throw BenchmarkError("The resize workloads require full shell history and a Vim alternate-screen round trip.")
        }
        // Some recording must fill each of the queue's bounds, or the bounded feeder goes untested.
        let slots = recordings.map(\.maximumQueuedSlots).max()!, bytes = recordings.map(\.maximumQueuedBytes).max()!
        let limits = recordings[0]
        guard slots == limits.queueSlotLimit, bytes == limits.queueByteLimit else {
            throw BenchmarkError("Every queue bound must fill, but the recordings queued at most \(slots) of "
                                 + "\(limits.queueSlotLimit) slots and \(bytes) of \(limits.queueByteLimit) bytes.")
        }
        promptResizes = try ResizeTiming.atPrompt()
        shellTransitions = try ShellTransitions.measure()
        replays = try ReplayTiming.measure()
        drawings = try DrawingTiming.measure()
        drags = try DragTiming.measure()
        accessibleText = try AccessibleTextTiming.measure()
        finds = try FindTiming.measure()
        backspace = try BackspaceTiming.measure()
        commands = try CommandTiming.measure()
        localAddresses = try LocalAddressTiming.measure()
    }

    func printTable() {
        print("\nHeadless recordings   120 Hz comparison interval 8.333 ms")
        printLoad(environment)
        print("Workload            Grid       Receive MiB/s   Chunk p95 µs   Recorded peak B/s    Rate / peak   Queue high B   Drain p95 ms")
        for sample in bulk {
            let history = "Full \(sample.historyLimit / 1_000)k"
            let name = sample.readerCopy ? history + ", copy held" : sample.fullHistory ? history + " history" : "Plain ASCII"
            let prefix = columns(name, sample.grid)
            print(prefix + String(format: "%13.2f %14.3f", sample.receiveMiBPerSecond,
                                  Double(sample.chunkTime.p95Nanoseconds) / 1e3))
        }
        print(columns("OSC 52 copy, read", largeCopy.grid)
              + String(format: "%13.2f %14.3f", largeCopy.receiveMiBPerSecond,
                       Double(largeCopy.chunkTime.p95Nanoseconds) / 1e3)
              + (largeCopy.instructions.map { String(format: "   %llu instructions", $0) } ?? ""))
        let build = bellsAndNotifications
        print(columns("Bell, notification", build.grid)
              + String(format: "%13.2f %14.3f", build.receiveMiBPerSecond, Double(build.chunkTime.p95Nanoseconds) / 1e3)
              + (build.instructions.map { String(format: "   %llu instructions", $0) } ?? ""))
        print(columns("Pointer shapes", pointerShapes.grid)
              + String(format: "%13.2f %14.3f", pointerShapes.receiveMiBPerSecond,
                       Double(pointerShapes.chunkTime.p95Nanoseconds) / 1e3)
              + (pointerShapes.instructions.map { String(format: "   %llu instructions", $0) } ?? ""))
        print(columns("Kitty images, read", imageUpload.grid)
              + String(format: "%13.2f %14.3f", imageUpload.receiveMiBPerSecond,
                       Double(imageUpload.chunkTime.p95Nanoseconds) / 1e3)
              + (imageUpload.instructions.map { String(format: "   %llu instructions", $0) } ?? ""))
        for recording in recordings {
            let prefix = columns(recording.name, recording.initialGrid)
            print(prefix + String(format: "%13.2f %14.3f %19d %14.2f %14d %14.3f", recording.receiveMiBPerSecond,
                                  Double(recording.chunkTime.p95Nanoseconds) / 1e3, recording.fixturePeakBytesInOneSecond,
                                  recording.fixturePeakMultiple, recording.maximumQueuedBytes,
                                  Double(recording.burstDrain.p95Nanoseconds) / 1e6))
        }
        for recording in recordings {
            if let time = recording.paletteChangeTime {
                print("\nHost palette change (\(recording.name)): p50 \(time.p50Nanoseconds) ns, p95 \(time.p95Nanoseconds) ns.")
            }
        }
        print("\nResize              Screen       From → To          Active history   Normal history   p50 ms   p95 ms")
        for (name, resizes) in recordings.map({ ($0.name, $0.resizes) }) + [("zsh prompt", promptResizes)] {
            for resize in resizes {
                let name = name.padding(toLength: 20, withPad: " ", startingAt: 0)
                let screen = resize.alternate ? "alternate    " : "normal       "
                let grid = "\(resize.from) → \(resize.to)".padding(toLength: 18, withPad: " ", startingAt: 0)
                print(name + screen + grid + String(format: "%14d %16d %8.3f %8.3f", resize.historyRowsBefore,
                                                    resize.normalHistoryRowsBefore,
                                                    Double(resize.timing.p50Nanoseconds) / 1e6,
                                                    Double(resize.timing.p95Nanoseconds) / 1e6))
            }
        }
        print("\nShell transitions at \(shellTransitions.grid)   History before → after   p50 µs   p95 µs")
        for (name, sample) in [("Start new shell", shellTransitions.startNewShell),
                               ("Prepare for replay", shellTransitions.prepareForReplay)] {
            print(name.padding(toLength: 23, withPad: " ", startingAt: 0)
                  + String(format: "%9d → %-9d %8.3f %8.3f", sample.historyRowsBefore, sample.historyRowsAfter,
                           Double(sample.timing.p50Nanoseconds) / 1e3, Double(sample.timing.p95Nanoseconds) / 1e3))
        }
        print("\nReplay              Grid    History rows   Replay bytes   p50 ms   p95 ms   Instructions")
        for replay in replays {
            print(columns(replay.screen, replay.grid)
                  + String(format: "%12d %14d %8.3f %8.3f ", replay.historyRows, replay.replayBytes,
                           Double(replay.timing.p50Nanoseconds) / 1e6, Double(replay.timing.p95Nanoseconds) / 1e6)
                  + (replay.instructions.map { String(format: "%14llu", $0) } ?? "     uncounted"))
        }
        print("\nDrawing             Grid       Quads   Glyphs   Links   Cold p50 ms   Cold p95 ms   Cold instructions"
              + "   Warm p50 µs   Warm p95 µs")
        for drawing in drawings {
            print(columns(drawing.screen, drawing.grid)
                  + String(format: "%9d %8d %7d %13.3f %13.3f", drawing.quads, drawing.glyphs, drawing.foundLinks,
                           Double(drawing.cold.p50Nanoseconds) / 1e6, Double(drawing.cold.p95Nanoseconds) / 1e6)
                  + (drawing.coldInstructions.map { String(format: "%20llu", $0) } ?? "           uncounted")
                  + String(format: "%14.3f %13.3f", Double(drawing.warm.p50Nanoseconds) / 1e3,
                           Double(drawing.warm.p95Nanoseconds) / 1e3))
        }
        print("\nDrag on linked log  Grid       Moves   Drawn   Most rows built   Move p50 µs   Move p95 µs")
        for drag in drags {
            print(columns(drag.gesture, drag.grid)
                  + String(format: "%9d %7d %17d %13.3f %13.3f", drag.moves, drag.drawn, drag.mostRowsBuilt,
                           Double(drag.move.p50Nanoseconds) / 1e3, Double(drag.move.p95Nanoseconds) / 1e3))
        }
        print("\nAccessible text     Grid       Lines   UTF-16 units   p50 µs   p95 µs   Instructions")
        print(columns(accessibleText.screen, accessibleText.grid)
              + String(format: "%9d %14d %8.3f %8.3f ", accessibleText.lines, accessibleText.units,
                       Double(accessibleText.build.p50Nanoseconds) / 1e3,
                       Double(accessibleText.build.p95Nanoseconds) / 1e3)
              + (accessibleText.instructions.map { String(format: "%14llu", $0) } ?? "     uncounted"))
        print("\nFind in shell-log    Grid       Matches   p50 µs   p95 µs   Instructions"
              + "   Closed p50 µs   Closed p95 µs")
        for find in finds {
            print(columns(find.workload, find.grid)
                  + String(format: "%9d %8.3f %8.3f ", find.matches, Double(find.find.p50Nanoseconds) / 1e3,
                           Double(find.find.p95Nanoseconds) / 1e3)
                  + (find.instructions.map { String(format: "%14llu", $0) } ?? "     uncounted")
                  + (find.closed.map { String(format: "%16.3f %15.3f", Double($0.p50Nanoseconds) / 1e3,
                                              Double($0.p95Nanoseconds) / 1e3) } ?? ""))
        }
        print("\nErasing a command   Grid       Keys   Fading p50 µs   Fading p95 µs   Instructions"
              + "   Plain p50 µs   Plain p95 µs")
        print(columns(backspace.workload, backspace.grid)
              + String(format: "%8d %15.3f %15.3f ", backspace.keys, Double(backspace.fading.p50Nanoseconds) / 1e3,
                       Double(backspace.fading.p95Nanoseconds) / 1e3)
              + (backspace.instructions.map { String(format: "%14llu", $0) } ?? "     uncounted")
              + String(format: "%15.3f %14.3f", Double(backspace.plain.p50Nanoseconds) / 1e3,
                       Double(backspace.plain.p95Nanoseconds) / 1e3))
        print("\nMarked session      Grid      Commands   Jumps   Jump p50 µs   Jump p95 µs   Selections"
              + "   Select p50 µs   Select p95 µs")
        print(columns("Commands", commands.grid)
              + String(format: "%9d %7d %13.3f %13.3f %12d %15.3f %15.3f", commands.commands, commands.jumps,
                       Double(commands.jump.p50Nanoseconds) / 1e3, Double(commands.jump.p95Nanoseconds) / 1e3,
                       commands.selections, Double(commands.select.p50Nanoseconds) / 1e3,
                       Double(commands.select.p95Nanoseconds) / 1e3))
        print("\nHovering a build     Grid      Lines   Moves   Move p50 µs   Move p95 µs")
        print(columns("Build log", commands.grid)
              + String(format: "%9d %7d %13.3f %13.3f", commands.buildLines, commands.hovers,
                       Double(commands.hover.p50Nanoseconds) / 1e3, Double(commands.hover.p95Nanoseconds) / 1e3))
        print("\nLocal addresses      Grid       Listed   p50 µs   p95 µs   Instructions")
        for sample in localAddresses {
            print(columns(sample.workload, sample.grid)
                  + String(format: "%9d %8.3f %8.3f ", sample.listed, Double(sample.read.p50Nanoseconds) / 1e3,
                           Double(sample.read.p95Nanoseconds) / 1e3)
                  + (sample.instructions.map { String(format: "%14llu", $0) } ?? "     uncounted"))
        }
    }

    private func columns(_ name: String, _ grid: BenchmarkGrid) -> String {
        name.padding(toLength: 20, withPad: " ", startingAt: 0)
        + grid.description.padding(toLength: 8, withPad: " ", startingAt: 0)
    }
}
