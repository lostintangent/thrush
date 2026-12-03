import Darwin
import Foundation
import Thrush
#if os(macOS)
import IOKit.ps
#else
import UIKit
#endif

/// Measures the packaged app the way a person uses it. Drawing plays a fixed workload on the bare view,
/// then typing sends keys through the sample's window to the mock server's prompt test and times each
/// echo to the screen. On iPhone the keyboard then hides and rises under a prompt and an agent's footer, with
/// the server's answer to each resize landing partway through the motion and after it, the app turns the key row
/// off and on over the keyboard under the prompt, and the key row hides and rises alone with a hardware keyboard
/// connected.
/// Counts that break a renderer promise fail the run, and so does a row that leaves the key row's path or a
/// keyboard motion that doesn't send one resize before the key row starts moving.
/// Timings are only reported, apart from the few rules a slow machine can miss, which `budget` checks.
@MainActor
enum AppBenchmark {
    struct Report: Encodable {
        let recordedAt: Date
        let environment: Environment
        let columns: Int
        let rows: Int
        let drawing: Drawing
        let typing: Typing
        let keyboard: Keyboard?
        /// The timings that missed their budgets under `--record-timing`.
        let missedBudgets: [String]
    }

    /// Whether a missed budget is recorded rather than failing the run. A hosted runner's three cores measure the
    /// runner more than Thrush, so the release run passes `--record-timing`, and a Mac or a phone gates on them.
    private(set) static var recordsTiming = false
    private(set) static var missedBudgets: [String] = []

    /// Fails the run when a timing misses its budget, or records it under `--record-timing`.
    static func budget(_ met: Bool, _ miss: @autoclosure () -> String) throws {
        guard !met else { return }
        guard recordsTiming else { throw Failure(miss()) }
        missedBudgets.append(miss())
        FileHandle.standardOutput.write(Data(("Missed a budget: " + miss() + "\n").utf8))
    }

    /// How long a wait with this budget runs before it counts as a hang. Under `--record-timing` a wait can run past
    /// its budget, which it records, up to two minutes.
    static func hangLimit(_ budget: Double) -> Double { recordsTiming ? max(budget, 120) : budget }

    static func run(in host: E2EHost, size: Terminal.Size, reportURL: URL, recordsTiming: Bool) async throws {
        #if DEBUG
        throw Failure("Build the end-to-end test app in Release to benchmark it.")
        #else
        self.recordsTiming = recordsTiming
        missedBudgets = []
        let environment = try Environment()
        let frames = RenderFrameObservations(view: host.view)
        defer { frames.stop() }
        let drawing = try await Drawing.measure(on: host.view, size: size, frames: frames, reportURL: reportURL)
        let session = try await host.showSample()
        let typing = try await Typing.measure(on: host.view, session: session, frames: frames,
                                              interval: drawing.displayIntervalSeconds, reportURL: reportURL)
        #if os(iOS)
        let keyboard = try await Keyboard.measure(on: host.view, probe: NativeInteractionProbe(view: host.view),
                                                  reportURL: reportURL)
        #else
        let keyboard: Keyboard? = nil
        #endif
        let report = Report(recordedAt: Date(), environment: environment, columns: size.columns, rows: size.rows,
                            drawing: drawing, typing: typing, keyboard: keyboard, missedBudgets: missedBudgets)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try (encoder.encode(report) + Data([0x0A])).write(to: reportURL, options: .atomic)
        // Unbuffered, so the simulator's console hears it before the runner ends the app.
        FileHandle.standardOutput.write(Data((report.summary + "\n").utf8))
        #endif
    }

    /// The 95th percentile in milliseconds, or nil without any times.
    nonisolated static func p95(_ seconds: [Double]) -> Double? {
        guard !seconds.isEmpty else { return nil }
        let ordered = seconds.sorted()
        return ordered[max(0, Int((0.95 * Double(ordered.count)).rounded(.up)) - 1)] * 1_000
    }

    nonisolated static func milliseconds(_ value: Double?) -> String {
        value.map { String(format: "%.3f", $0) } ?? "none"
    }

    nonisolated static func milliseconds(seconds: Double?) -> String {
        milliseconds(seconds.map { $0 * 1_000 })
    }

    /// Where the app ran and what it was built from.
    struct Environment: Encodable {
        let commit: String
        let worktreeDirty: Bool
        let toolchain: String
        let hardwareModel: String
        let operatingSystem: String
        let destination: String
        let coreCount: Int
        let loadAverage: [Double]
        let contended: Bool
        let thermalState: String
        let lowPowerMode: Bool
        let powerSource: String

        @MainActor init() throws {
            let info = ProcessInfo.processInfo
            let bundle = Bundle.main
            commit = bundle.object(forInfoDictionaryKey: "ThrushGitCommit") as? String ?? "unknown"
            worktreeDirty = bundle.object(forInfoDictionaryKey: "ThrushWorktreeDirty") as? Bool ?? true
            toolchain = bundle.object(forInfoDictionaryKey: "ThrushToolchain") as? String ?? "unknown"
            operatingSystem = info.operatingSystemVersionString
            coreCount = info.activeProcessorCount
            var load = Array(repeating: 0.0, count: 3)
            let available = getloadavg(&load, 3)
            loadAverage = Array(load.prefix(max(0, Int(available))))
            contended = loadAverage.first.map { $0 > Double(info.activeProcessorCount) } ?? false
            thermalState = switch info.thermalState {
            case .nominal: "nominal"
            case .fair: "fair"
            case .serious: "serious"
            case .critical: "critical"
            @unknown default: "unknown"
            }
            lowPowerMode = info.isLowPowerModeEnabled
            #if os(macOS)
            hardwareModel = Self.sysctlString("hw.model")
            destination = "macOS"
            powerSource = IOPSCopyPowerSourcesInfo().flatMap {
                IOPSGetProvidingPowerSourceType($0.takeRetainedValue())?.takeUnretainedValue() as String?
            } ?? "unknown"
            #elseif targetEnvironment(simulator)
            hardwareModel = info.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "unknown"
            destination = "iOS Simulator"
            powerSource = "simulated"
            #else
            hardwareModel = Self.sysctlString("hw.machine")
            destination = "iOS"
            let device = UIDevice.current
            let previous = device.isBatteryMonitoringEnabled
            device.isBatteryMonitoringEnabled = true
            powerSource = switch device.batteryState {
            case .unplugged: "Battery"
            case .charging, .full: "External"
            default: "unknown"
            }
            device.isBatteryMonitoringEnabled = previous
            #endif
            let unknown = [("commit", commit), ("toolchain", toolchain), ("hardware model", hardwareModel)]
                .filter { $0.1 == "unknown" }.map(\.0)
            guard unknown.isEmpty else {
                throw Failure("The report can't name its \(unknown.joined(separator: ", ")). Build the app with scripts/build-app.sh.")
            }
        }

        private static func sysctlString(_ name: String) -> String {
            var length = 0
            guard sysctlbyname(name, nil, &length, nil, 0) == 0, length > 1 else { return "unknown" }
            var bytes = [UInt8](repeating: 0, count: length)
            let result = bytes.withUnsafeMutableBytes { sysctlbyname(name, $0.baseAddress, &length, nil, 0) }
            return result == 0 ? String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self) : "unknown"
        }
    }
}

extension AppBenchmark.Report {
    /// The measured values as a person reads them, one table per half.
    var summary: String {
        typealias Benchmark = AppBenchmark
        let ms = Benchmark.milliseconds(_:)
        let interval = drawing.displayIntervalSeconds
        let load = environment.loadAverage.map { String(format: "%.2f", $0) }.joined(separator: " ")
        var lines = [
            "\(environment.destination)   \(environment.hardwareModel)   \(columns) × \(rows)   "
                + "\(Benchmark.milliseconds(seconds: interval)) ms display interval   \(environment.commit.prefix(12))"
                + (environment.worktreeDirty ? " dirty" : ""),
            "Load \(load)   \(environment.coreCount) cores\(environment.contended ? " contended" : "")   "
                + "thermal \(environment.thermalState)   power \(environment.powerSource)",
            "",
        ]
        var drawingTable = [["Drawing", "frames", "CPU p95 ms", "GPU p95 ms", "receipt → presented p95 ms",
                             "over 2 intervals", "uploads", "max rows"]]
        for operation in drawing.operations {
            drawingTable.append([operation.operation, "\(operation.frames)", ms(operation.cpuP95Milliseconds),
                                 ms(operation.gpuP95Milliseconds), ms(operation.receiptToPresentationP95Milliseconds),
                                 "\(operation.overTwoDisplayIntervals)", "\(operation.glyphUploads)",
                                 "\(operation.maximumRowsPrepared)"])
        }
        lines += Self.aligned(drawingTable)
        let cold = drawing.samples[0].frame
        let blink = drawing.blink
        let cursor = drawing.blinkingCursor
        let synchronized = drawing.synchronizedOutput
        lines += [
            "Shader compile \(Benchmark.milliseconds(seconds: cold.shaderCompileSeconds)) ms   "
                + "first content \(Benchmark.milliseconds(seconds: cold.firstFrameSeconds)) ms",
            "Frames while idle   settled \(drawing.settled.submissions)   hidden view \(drawing.hiddenView.submissions)   "
                + "background \(drawing.background.submissions)",
            String(format: "Blinking text   %d frames in %.3f s, allowed %d to %d   %d rows   %d uploads   Reduce Motion %d   steady %d",
                   blink.submissions, blink.seconds, blink.minimumSubmissions, blink.maximumSubmissions, blink.rowsPrepared,
                   blink.glyphUploads, blink.reducedMotion.submissions, blink.steady.submissions),
            String(format: "Blinking cursor   %d frames in %.3f s, allowed %d to %d   %d rows   %d uploads   %d bytes   "
                   + "unfocused %d   preferred steady %d   program steady %d",
                   cursor.submissions, cursor.seconds, cursor.minimumSubmissions, cursor.maximumSubmissions, cursor.rowsPrepared,
                   cursor.glyphUploads, cursor.bytesAllocated, cursor.unfocused.submissions, cursor.preferredSteady.submissions,
                   cursor.programSteady.submissions),
            String(format: "Synchronized output   %d frames while held   %d on close   %d on watchdog after %.3f s   %d idle",
                   synchronized.submissionsWhileHeld, synchronized.submissionsOnClose, synchronized.submissionsOnWatchdog,
                   synchronized.watchdogSeconds, synchronized.idle.submissions),
            "",
        ]
        lines += Self.aligned([
            ["Typing", "presented", "key → send p95 ms", "key → receipt p95 ms", "receipt → presented p95 ms",
             "key → visible echo p95 ms", "over 2 intervals"],
            ["echo", "\(typing.keys.count - typing.unpresented) of \(typing.keys.count)", ms(typing.keyToSendP95Milliseconds),
             ms(typing.keyToReceiptP95Milliseconds), ms(typing.receiptToPresentationP95Milliseconds),
             ms(typing.keyToVisibleEchoP95Milliseconds), "\(typing.overTwoDisplayIntervals)"],
        ])
        if let keyboard {
            let points = { (value: Double) in String(format: "%.2f", value) }
            lines += [""] + Self.aligned([["Keyboard", "answer", "frames", "resize at ms", "key row moves ms",
                                           "answer at ms", "gap at start pt", "gap at end pt", "off the key row's path pt",
                                           "under the key row pt", "blank above pt"]]
                + keyboard.motions.map { motion in
                    [motion.name, motion.answer, "\(motion.frames.count)",
                     motion.resizeSeconds.map { String(format: "%.0f", $0 * 1_000) }.joined(separator: ", "),
                     String(format: "%.0f–%.0f", motion.keyRowStartSeconds * 1_000, motion.keyRowSeconds * 1_000),
                     String(format: "%.0f", motion.answerSeconds * 1_000),
                     points(motion.gapAtStart), points(motion.gapAtEnd), points(motion.largestDeparture),
                     points(motion.largestOverlap), points(motion.largestBlankAbove)]
                })
            lines += keyboard.retries
        }
        lines += missedBudgets.map { "Missed a budget: " + $0 }
        return lines.joined(separator: "\n")
    }

    private static func aligned(_ rows: [[String]]) -> [String] {
        let widths = rows[0].indices.map { column in rows.map { $0[column].count }.max() ?? 0 }
        return rows.map { row in
            zip(row.dropLast(), widths).map { $0.padding(toLength: $1, withPad: " ", startingAt: 0) }
                .joined(separator: "   ") + "   " + row[row.count - 1]
        }
    }
}
