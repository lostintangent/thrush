import CryptoKit
import Foundation
import QuartzCore
import Thrush
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension AppBenchmark {
    struct Sample: Encodable {
        let operation: String
        var frame: FrameMeasurement

        var receiptToPresentation: Double? {
            guard let presented = frame.presentedTime, let received = frame.receivedAt else { return nil }
            return presented - received
        }
    }

    struct Operation: Encodable {
        let operation: String
        let frames: Int
        let unpresented: Int
        let cpuP95Milliseconds: Double?
        let gpuP95Milliseconds: Double?
        let receiptToPresentationP95Milliseconds: Double?
        let overTwoDisplayIntervals: Int
        let glyphUploads: Int
        let maximumRowsPrepared: Int
    }

    struct Idle: Encodable {
        let seconds: Double
        let submissions: Int
    }

    /// Blinking text submits frames only during its fades, and none under Reduce Motion
    /// or once the text stops blinking.
    struct Blink: Encodable {
        let seconds: Double
        let submissions: Int
        let minimumSubmissions: Int
        let maximumSubmissions: Int
        let rowsPrepared: Int
        let glyphUploads: Int
        let reducedMotion: Idle
        let steady: Idle
    }

    /// A cursor that takes typing submits a frame at each switch of its blink, and none once it stops taking typing
    /// or the person or the program holds it steady.
    struct BlinkingCursor: Encodable {
        let seconds: Double
        let submissions: Int
        let minimumSubmissions: Int
        let maximumSubmissions: Int
        let rowsPrepared: Int
        let glyphUploads: Int
        let bytesAllocated: Int
        let unfocused: Idle
        let preferredSteady: Idle
        let programSteady: Idle
    }

    /// A held update draws nothing until it closes, and the watchdog releases one that never does.
    struct SynchronizedOutput: Encodable {
        let submissionsWhileHeld: Int
        let submissionsOnClose: Int
        let submissionsOnWatchdog: Int
        let watchdogSeconds: Double
        let idle: Idle
    }

    struct Drawing: Encodable {
        let workloadSHA256: String
        let displayIntervalSeconds: Double
        let operations: [Operation]
        let samples: [Sample]
        let settled: Idle
        let hiddenView: Idle
        let background: Idle
        let blink: Blink
        let blinkingCursor: BlinkingCursor
        let synchronizedOutput: SynchronizedOutput

        /// Draws a fixed workload on the bare view and checks every count the row cache, glyph atlas and
        /// frame pacing promise. Each failure names its measured value.
        @MainActor static func measure(on view: TerminalMetalView, size: Terminal.Size, frames: RenderFrameObservations,
                            reportURL: URL) async throws -> Drawing {
            guard size.columns >= 24, size.rows >= 2 else {
                throw Failure("The app benchmark needs at least 24 × 2 cells, but the window holds \(size.columns) × \(size.rows).")
            }
            let collector = FrameCollector(view: view, size: size, frames: frames)
            view.reset()
            // Keep the same glyphs and styles for every warm frame. Neither cursor motion nor
            // reflow to a different viewport is allowed to hide the cost of a new glyph upload.
            let line = "\u{1b}[36mA翼🐦Z\u{1b}[0m 0123456789"
            let full = (1...size.rows).map { "\u{1b}[\($0);1H" + line }.joined() + "\u{1b}[1;1H"
            try await collector.apply("\u{1b}[?12l" + full, as: "cold")
            let first = collector.terminal.snapshot().rows[0]
            guard first[0].text == "A", first[1].text == "翼", first[1].width == 2, first[2].width == 0,
                  first[3].text == "🐦", first[3].width == 2, first[4].width == 0, first[5].text == "Z" else {
                throw Failure("A翼🐦Z must occupy six cells, but the first row starts "
                              + (0..<6).map { "\(first[$0].text)/\(first[$0].width)" }.joined(separator: " ") + ".")
            }
            let interval = try await DisplayInterval.measure(on: view)
            for _ in 0..<10 {
                try await collector.apply("\u{1b}[1;6H", as: "cursor")
                try await collector.apply("\u{1b}[1;9H89", as: "oneRow")
                try await collector.apply("\u{1b}[\(size.rows);1H\r\n" + line, as: "scroll")
                try await collector.apply(full, as: "full")
            }
            let settled = try await observeIdle(view)
            try require(settled, "The settled screen")
            let blink = try await observeBlink(collector, interval: interval)
            let prefersSteadyCursor = view.prefersNonBlinkingCursor
            let blinkingCursor = try await observeBlinkingCursor(collector)

            // Hide the drawing as a covered view does, with the cursor still blinking. Keep an update pending, so
            // a view that merely suppresses its timer fails.
            view.setDrawingVisible(false)
            let hiddenView = try await observeIdle(view) {
                _ = collector.terminal.write("\u{1b}[1;3H".utf8)
                view.display(collector.terminal)
            }
            try require(hiddenView, "The hidden view")
            view.setDrawingVisible(true)
            // Returning may submit the pending generation. Wait for it before the operating system's own transition.
            try await collector.show("\u{1b}[1;6H")
            let background = try await LifecycleObserver(view: view).measure(reportURL: reportURL) {
                _ = collector.terminal.write("\u{1b}[1;3H".utf8)
                view.display(collector.terminal)
            }
            try require(background, "The backgrounded app")
            try await collector.observeChange {
                view.blinksCursor = false
                view.prefersNonBlinkingCursor = prefersSteadyCursor
            }
            let synchronizedOutput = try await observeSynchronizedOutput(collector)

            var samples = collector.samples
            for index in samples.indices { samples[index].frame = try frames.presented(samples[index].frame) }
            try check(samples, rows: size.rows)
            return Drawing(workloadSHA256: collector.hash.finalize().map { String(format: "%02x", $0) }.joined(),
                           displayIntervalSeconds: interval, operations: summarize(samples, interval: interval), samples: samples, settled: settled,
                           hiddenView: hiddenView, background: background, blink: blink, blinkingCursor: blinkingCursor,
                           synchronizedOutput: synchronizedOutput)
        }

        /// The cold frame compiles the shader and fills the atlas. Warm frames reuse both and prepare only changed rows.
        private static func check(_ samples: [Sample], rows: Int) throws {
            let cold = samples[0].frame
            guard let compile = cold.shaderCompileSeconds, let content = cold.firstFrameSeconds,
                  compile > 0, compile <= content else {
                throw Failure("The cold frame reported shader compile \(milliseconds(seconds: cold.shaderCompileSeconds)) ms and "
                              + "first content \(milliseconds(seconds: cold.firstFrameSeconds)) ms. Compiling takes time and comes first.")
            }
            guard cold.glyphUploads > 0, cold.rowsPrepared == rows else {
                throw Failure("The cold frame uploaded \(cold.glyphUploads) glyphs and prepared \(cold.rowsPrepared) of \(rows) rows. "
                              + "It uploads its glyphs and prepares every row.")
            }
            var previous: UInt64?
            for (index, sample) in samples.enumerated() {
                let frame = sample.frame
                let name = "Frame \(index), \(sample.operation),"
                guard frame.gpuCompleted, let received = frame.receivedAt else {
                    throw Failure("\(name) has no completed GPU command or no receipt.")
                }
                guard received <= frame.submittedAt, frame.presentedTime.map({ $0 >= frame.submittedAt }) ?? true else {
                    throw Failure("\(name) went out of order: received \(received), submitted \(frame.submittedAt), "
                                  + "presented \(frame.presentedTime.map { "\($0)" } ?? "never").")
                }
                if let previous, previous >= frame.generation {
                    throw Failure("\(name) shows generation \(frame.generation) after generation \(previous).")
                }
                previous = frame.generation
                guard index == 0 || frame.glyphUploads == 0 else {
                    throw Failure("\(name) uploaded \(frame.glyphUploads) glyphs, but warm frames reuse the atlas.")
                }
                if ["cursor", "oneRow"].contains(sample.operation), frame.rowsPrepared > 1 {
                    throw Failure("\(name) prepared \(frame.rowsPrepared) rows, over the 1 it changes.")
                }
                if sample.operation == "full", frame.rowsPrepared != rows {
                    throw Failure("\(name) prepared \(frame.rowsPrepared) of \(rows) rows. A full redraw prepares every row.")
                }
            }
        }

        private static func summarize(_ samples: [Sample], interval: Double) -> [Operation] {
            ["cold", "cursor", "oneRow", "scroll", "full"].map { operation in
                let matching = samples.filter { $0.operation == operation }
                let latency = matching.compactMap(\.receiptToPresentation)
                return Operation(operation: operation, frames: matching.count, unpresented: matching.count - latency.count,
                                 cpuP95Milliseconds: p95(matching.map(\.frame.cpuPreparationSeconds)),
                                 gpuP95Milliseconds: p95(matching.compactMap(\.frame.gpuSeconds)),
                                 receiptToPresentationP95Milliseconds: p95(latency),
                                 overTwoDisplayIntervals: latency.filter { $0 > 2 * interval }.count,
                                 glyphUploads: matching.map(\.frame.glyphUploads).reduce(0, +),
                                 maximumRowsPrepared: matching.map(\.frame.rowsPrepared).max() ?? 0)
            }
        }

        @MainActor private static func observeIdle(_ view: TerminalMetalView, for seconds: Double = 1,
                                        after change: () -> Void = {}) async throws -> Idle {
            let before = view.submissionCount
            let start = CACurrentMediaTime()
            change()
            try await Task.sleep(for: .seconds(seconds))
            return Idle(seconds: CACurrentMediaTime() - start, submissions: view.submissionCount - before)
        }

        private static func require(_ idle: Idle, _ subject: String) throws {
            guard idle.submissions == 0 else {
                throw Failure(String(format: "%@ submitted %d frames in %.3f s. It submits none.", subject, idle.submissions, idle.seconds))
            }
        }

        /// Blinks digits the warm rounds already uploaded, then restores them. The bytes stay
        /// outside the hashed workload, and the screen afterwards matches the screen before.
        @MainActor private static func observeBlink(_ collector: FrameCollector, interval: Double) async throws -> Blink {
            let view = collector.view
            let systemSetting = view.reducesMotion
            view.reducesMotion = false
            defer { view.reducesMotion = systemSetting }
            try await collector.show("\u{1b}[1;8H\u{1b}[5m0123\u{1b}[0m\u{1b}[1;1H")
            let start = CACurrentMediaTime()
            let blinking = try await observeIdle(view, for: 2 * TextBlink.period)
            let blinkFrames = collector.frames.completions(since: start)
            // The pacer draws at up to 60 Hz during the fades, plus the frame that ends each one.
            // Fewer than 10 frames a second would no longer read as a fade.
            let cycles = blinking.seconds / TextBlink.period
            let fading = cycles * (TextBlink.fadeOut + TextBlink.fadeIn)
            let minimum = Int(fading * 10)
            let maximum = Int((fading * min(1 / interval, 60)).rounded(.up)) + 2 * Int(cycles.rounded(.up)) + 1
            let rows = blinkFrames.map(\.rowsPrepared).reduce(0, +)
            let uploads = blinkFrames.map(\.glyphUploads).reduce(0, +)
            // More frames than the fades allow is a renderer bug anywhere, and so is a fade that draws no frame.
            // Fewer than 10 a second above that can be a slow machine's late wakes.
            guard blinking.submissions <= maximum else {
                throw Failure(String(format: "Blinking text submitted %d frames in %.3f s, over the %d its fades allow.",
                                     blinking.submissions, blinking.seconds, maximum))
            }
            // A fade cut by the window's start or end may draw nothing inside it.
            let everyFade = max(Int(2 * cycles) - 1, 1)
            guard blinking.submissions >= everyFade else {
                throw Failure(String(format: "Blinking text submitted %d frames in %.3f s, fewer than one for each of its %d fades.",
                                     blinking.submissions, blinking.seconds, everyFade))
            }
            try budget(blinking.submissions >= minimum,
                       String(format: "Blinking text submitted %d frames in %.3f s, under the %d its fades take.",
                              blinking.submissions, blinking.seconds, minimum))
            guard rows == 0, uploads == 0 else {
                throw Failure("Blinking text prepared \(rows) rows and uploaded \(uploads) glyphs. Its fades change only ink.")
            }
            try await collector.observeChange { view.reducesMotion = true }
            let reducedMotion = try await observeIdle(view, for: TextBlink.period)
            try require(reducedMotion, "Blinking text under Reduce Motion")
            view.reducesMotion = false
            try await collector.show("\u{1b}[1;8H0123\u{1b}[1;1H")
            let steady = try await observeIdle(view, for: TextBlink.period)
            try require(steady, "Text that stopped blinking")
            return Blink(seconds: blinking.seconds, submissions: blinking.submissions, minimumSubmissions: minimum,
                         maximumSubmissions: maximum, rowsPrepared: rows, glyphUploads: uploads,
                         reducedMotion: reducedMotion, steady: steady)
        }

        /// Blinks the block cursor at the start of the first row and holds it steady each way a view or program can.
        /// It leaves the cursor blinking, so the hidden view and the backgrounded app are checked with it on.
        @MainActor private static func observeBlinkingCursor(_ collector: FrameCollector) async throws -> BlinkingCursor {
            let view = collector.view
            try await collector.observeChange {
                view.prefersNonBlinkingCursor = false
                view.blinksCursor = true
            }
            let allocated = view.device?.currentAllocatedSize ?? 0
            let start = CACurrentMediaTime()
            let blinking = try await observeIdle(view, for: 4 * CursorBlink.interval)
            let blinkFrames = collector.frames.completions(since: start)
            // One frame for each switch between shown and hidden. A late wake delays a switch without dropping
            // one, and either bound allows a switch for a late wake.
            let switches = blinking.seconds / CursorBlink.interval
            let minimum = Int(switches) - 1
            let maximum = Int(switches.rounded(.up)) + 1
            let rows = blinkFrames.map(\.rowsPrepared).reduce(0, +)
            let uploads = blinkFrames.map(\.glyphUploads).reduce(0, +)
            let bytes = (view.device?.currentAllocatedSize ?? 0) - allocated
            guard blinking.submissions <= maximum else {
                throw Failure(String(format: "The blinking cursor submitted %d frames in %.3f s, over the %d its switches allow.",
                                     blinking.submissions, blinking.seconds, maximum))
            }
            // The minimum is already one frame for each switch, less one the window can cut, so it gates everywhere.
            guard blinking.submissions >= minimum else {
                throw Failure(String(format: "The blinking cursor submitted %d frames in %.3f s, under the %d its switches take.",
                                     blinking.submissions, blinking.seconds, minimum))
            }
            guard rows == 0, uploads == 0, bytes == 0 else {
                throw Failure("The blinking cursor prepared \(rows) rows, uploaded \(uploads) glyphs and allocated \(bytes) bytes. "
                              + "Its switches only show or skip the cursor's draw.")
            }
            try await collector.observeChange { view.drawsFocused = false }
            let unfocused = try await observeIdle(view, for: 2 * CursorBlink.interval)
            try require(unfocused, "The cursor of an unfocused view")
            try await collector.observeChange { view.drawsFocused = true }
            try await collector.observeChange { view.prefersNonBlinkingCursor = true }
            let preferredSteady = try await observeIdle(view, for: 2 * CursorBlink.interval)
            try require(preferredSteady, "The cursor under Prefer Non-Blinking Cursor")
            view.prefersNonBlinkingCursor = false
            try await collector.show("\u{1b}[2 q")
            let programSteady = try await observeIdle(view, for: 2 * CursorBlink.interval)
            try require(programSteady, "A steady block cursor that the program chose")
            try await collector.show("\u{1b}[0 q")
            return BlinkingCursor(seconds: blinking.seconds, submissions: blinking.submissions, minimumSubmissions: minimum,
                                  maximumSubmissions: maximum, rowsPrepared: rows, glyphUploads: uploads, bytesAllocated: bytes,
                                  unfocused: unfocused, preferredSteady: preferredSteady, programSteady: programSteady)
        }

        /// Opens DEC synchronized output three times without drawing, closes it once, then leaves one
        /// update open for the watchdog.
        @MainActor private static func observeSynchronizedOutput(_ collector: FrameCollector) async throws -> SynchronizedOutput {
            let view = collector.view
            let begin = "\u{1b}[?2026h", end = "\u{1b}[?2026l", rewrite = "\u{1b}[1;1H\u{1b}[K"
            // A drawn frame separates the foreground return from the first held update.
            try await collector.apply(rewrite + "ready", as: nil)
            let held = view.submissionCount
            let opened = collector.feed(begin + rewrite + "partial")
            try await Task.sleep(for: .milliseconds(50))
            collector.feed(rewrite + "replaced")
            collector.feed(begin + rewrite + "last partial")
            try await Task.sleep(for: .milliseconds(50))
            let whileHeld = view.submissionCount - held
            let closing = view.submissionCount
            let closed = try await collector.apply(rewrite + "complete" + end, as: nil, heldSince: opened.time)
            let onClose = view.submissionCount - closing
            // The counts hold only if the benchmark's own bytes reached the view inside the watchdog's second. A
            // stalled machine can deliver them later, and then the watchdog is right to release the update first.
            let closedInTime = closed.time - opened.time < 1
            try budget(closedInTime, String(format: "The benchmark closed its held update %.3f s after opening it, past the "
                                            + "1 s watchdog, so the close went unmeasured.", closed.time - opened.time))
            if closedInTime {
                guard whileHeld == 0 else { throw Failure("Synchronized output submitted \(whileHeld) frames while held. It submits none.") }
                guard onClose == 1 else { throw Failure("Synchronized output released \(onClose) frames on close. It releases one.") }
            }

            // Omit the close. The watchdog counts from the first open, not the latest receipt.
            let watched = view.submissionCount
            let unfinished = collector.feed(begin + rewrite + "unfinished")
            try await Task.sleep(for: .milliseconds(50))
            let released = try await collector.apply(rewrite + "watchdog", as: nil, heldSince: unfinished.time)
            let onWatchdog = view.submissionCount - watched
            let idle = try await observeIdle(view)
            let delay = released.frame.submittedAt - unfinished.time
            let fedInTime = released.time - unfinished.time < 1
            try budget(fedInTime, String(format: "The benchmark fed its unfinished update %.3f s after opening it, past the "
                                         + "1 s watchdog, so the release went unmeasured.", released.time - unfinished.time))
            guard !fedInTime || onWatchdog == 1 else {
                throw Failure("Synchronized output released \(onWatchdog) frames on its watchdog. It releases one.")
            }
            guard delay >= 1 else {
                throw Failure(String(format: "The watchdog released an unfinished update after %.3f s, before its 1 s deadline.", delay))
            }
            try require(idle, "Synchronized output once released")
            return SynchronizedOutput(submissionsWhileHeld: whileHeld, submissionsOnClose: onClose,
                                      submissionsOnWatchdog: onWatchdog, watchdogSeconds: delay, idle: idle)
        }
    }

    @MainActor
    final class FrameCollector {
        struct Update {
            let time: Double
            let frame: FrameMeasurement
        }

        let view: TerminalMetalView
        let frames: RenderFrameObservations
        var terminal: Terminal
        var hash = SHA256()
        var samples: [Sample] = []

        init(view: TerminalMetalView, size: Terminal.Size, frames: RenderFrameObservations) {
            self.view = view
            self.frames = frames
            terminal = Terminal(size: size)
        }

        /// Feeds hashed bytes and returns their receipt without waiting for a frame.
        @discardableResult
        func feed(_ string: String) -> (time: Double, generation: UInt64) {
            let bytes = Array(string.utf8)
            hash.update(data: bytes)
            let receipt = CACurrentMediaTime()
            _ = terminal.write(bytes)
            let generation = terminal.snapshot().generation
            view.display(terminal, receivedAt: receipt)
            return (receipt, generation)
        }

        /// Feeds hashed bytes and waits for their frame, recording it as a sample of the named operation. A frame
        /// that releases held output counts from the first held bytes' receipt.
        @discardableResult
        func apply(_ string: String, as operation: String?, heldSince: Double? = nil) async throws -> Update {
            let submissions = view.submissionCount
            let (receipt, generation) = feed(string)
            let frame = try await frames.frame(for: operation ?? "synchronized output", generation: generation,
                                               after: receipt, receivedAt: heldSince ?? receipt, initialSubmissions: submissions)
            if let operation { samples.append(Sample(operation: operation, frame: frame)) }
            return Update(time: receipt, frame: frame)
        }

        /// Draws bytes that belong to no measured workload.
        func show(_ string: String) async throws {
            let start = CACurrentMediaTime()
            _ = terminal.write(string.utf8)
            let submissions = view.submissionCount
            view.display(terminal)
            _ = try await frames.frame(for: "unmeasured update", generation: terminal.snapshot().generation, after: start,
                                       initialSubmissions: submissions)
        }

        func observeChange(_ change: () -> Void) async throws {
            let start = CACurrentMediaTime()
            let submissions = view.submissionCount
            change()
            _ = try await frames.frame(for: "view change", generation: terminal.snapshot().generation, after: start,
                                       initialSubmissions: submissions)
        }
    }
}

@MainActor
final class DisplayInterval: NSObject {
    private var periods: [Double] = []

    @objc private func tick(_ link: CADisplayLink) {
        let interval = link.targetTimestamp - link.timestamp
        if interval > 0, interval.isFinite { periods.append(interval) }
    }

    static func measure(on view: TerminalMetalView) async throws -> Double {
        let sample = DisplayInterval()
        #if os(macOS)
        let link = view.displayLink(target: sample, selector: #selector(tick(_:)))
        #else
        guard let link = view.window?.windowScene?.displayLink(target: sample, selector: #selector(tick(_:))) else {
            throw Failure("The window has no active scene display link.")
        }
        #endif
        link.add(to: .main, forMode: .common)
        defer { link.invalidate() }
        let deadline = CACurrentMediaTime() + 10
        while sample.periods.count < 12 {
            guard CACurrentMediaTime() < deadline else {
                throw Failure("The display link ticked \(sample.periods.count) times in 10 s, short of the 12 it measures.")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let ordered = sample.periods.sorted()
        return ordered[ordered.count / 2]
    }
}

/// Background timing comes only from actual native transitions. On the simulator the
/// runner brings another app forward, then foregrounds the existing Thrush process.
@MainActor
private final class LifecycleObserver: NSObject {
    private let view: TerminalMetalView
    private var start: (time: Double, frames: Int)?
    private var observation: AppBenchmark.Idle?
    private var whileBackgrounded: (() throws -> Void)?
    private var entryError: Error?

    init(view: TerminalMetalView) { self.view = view }

    @objc private func entered() {
        guard start == nil else { return }
        start = (CACurrentMediaTime(), view.submissionCount)
        do { try whileBackgrounded?() }
        catch { entryError = error }
    }

    @objc private func returning() {
        guard let start else { return }
        observation = .init(seconds: CACurrentMediaTime() - start.time, submissions: view.submissionCount - start.frames)
    }

    func measure(reportURL: URL, whileBackgrounded: @escaping () -> Void) async throws -> AppBenchmark.Idle {
        let center = NotificationCenter.default
        #if os(macOS)
        self.whileBackgrounded = whileBackgrounded
        let enter = NSApplication.didHideNotification
        let leave = NSApplication.willUnhideNotification
        #else
        let enteredMarker = reportURL.appendingPathExtension("background-entered")
        self.whileBackgrounded = {
            whileBackgrounded()
            // iOS may resume a suspended process. Acknowledge the actual UIKit
            // transition after recording the counter and feeding the pending update.
            try Data().write(to: enteredMarker, options: .atomic)
        }
        defer { try? FileManager.default.removeItem(at: enteredMarker) }
        let enter = UIScene.didEnterBackgroundNotification
        let leave = UIScene.willEnterForegroundNotification
        #endif
        center.addObserver(self, selector: #selector(entered), name: enter, object: nil)
        center.addObserver(self, selector: #selector(returning), name: leave, object: nil)
        defer { center.removeObserver(self) }
        #if os(macOS)
        NSApp.hide(nil)
        try await Task.sleep(for: .seconds(1.2))
        NSApp.unhide(nil)
        #else
        let marker = reportURL.appendingPathExtension("background-ready")
        try Data().write(to: marker, options: .atomic)
        defer { try? FileManager.default.removeItem(at: marker) }
        #endif
        // On iPhone the script gives the simulator two tries to bring Settings forward and the app back.
        let deadline = CACurrentMediaTime() + 150
        while observation == nil && entryError == nil {
            guard CACurrentMediaTime() < deadline else { throw Failure("The app did not go to the background and return within 150 s.") }
            try await Task.sleep(for: .milliseconds(20))
        }
        if let entryError { throw entryError }
        guard let observation, observation.seconds >= 1 else {
            throw Failure(String(format: "The app spent only %.3f s in the background, short of the 1 s observed.", observation?.seconds ?? 0))
        }
        return observation
    }
}
