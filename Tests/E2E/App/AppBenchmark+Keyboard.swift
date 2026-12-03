#if os(iOS)
import QuartzCore
import Thrush
import UIKit
#endif

extension AppBenchmark {
    /// The keyboard hiding and rising under a prompt on the last row and under an agent's footer, with the
    /// server's answer to the resize landing partway through the motion and after it, sampled from what Core
    /// Animation presents after each of its commits, at least 120 times a second. The software keyboard moves
    /// first, and under the prompt the app also turns the key row off over it, which takes the key row away at
    /// once, and on, which raises it from the keyboard's top. Then the key row moves alone,
    /// as it does with a hardware keyboard connected. The cursor's row must cover the same fraction of its way as
    /// the key row at every frame, even when the views around the terminal lay out again partway through, as output
    /// arriving makes them, and the answer must move nothing. Each motion must send the server one resize, before
    /// the key row starts moving.
    struct Keyboard: Encodable {
        struct Frame: Encodable {
            /// Seconds since the keyboard's change.
            let time: Double
            /// The key row's top and the bottom of the cursor's row before the change, in scene points.
            let keyRowTop: Double
            let rowBottom: Double
            /// How far the drawing's top sits below the clip's top, in scene points.
            let blankAbove: Double
            /// The rows of the grid the drawing shows.
            let rows: Int
            var gap: Double { keyRowTop - rowBottom }
        }

        /// How soon after the key row settles a held answer must show, distinguishing the lift's completion from
        /// the 1 s backstop and the 1 s "after" delay while tolerating a loaded runner.
        static let allowedHoldRelease = 0.25

        struct Motion: Encodable {
            let screen: String
            let keyboard: String
            /// Whether a hardware keyboard was connected, so the key row moved alone.
            let hardwareKeyboard: Bool
            /// When the server's answer lands: during the motion or after it.
            let answer: String
            let frames: [Frame]
            /// Seconds from the change until the key row starts moving, until it comes to rest, and until the drawing
            /// shows the new grid.
            let keyRowStartSeconds: Double
            let keyRowSeconds: Double
            let answerSeconds: Double
            /// Seconds from the change until each grid the terminal published, which it sends the server as a resize.
            let resizeSeconds: [Double]
            let gapAtStart: Double
            let gapAtEnd: Double
            /// The farthest the row gets from where riding the key row puts it, the same fraction of the way from
            /// its start to its end as the key row has come.
            let largestDeparture: Double
            /// How far the row ever went under the key row.
            let largestOverlap: Double
            /// The tallest empty band that opened above the drawing's top row during the motion.
            let largestBlankAbove: Double
            /// Whether a shrinking full-screen program holds its answer until the lift curve ends.
            var holdsForLift: Bool { screen == "footer" && keyboard == "show" }
            /// Whether the answer landed in the motion it was meant for, right after the lift when held, or after it.
            var answerLanded: Bool {
                if holdsForLift && answer == "during" {
                    return answerSeconds >= keyRowSeconds && answerSeconds - keyRowSeconds <= Keyboard.allowedHoldRelease
                }
                return (answerSeconds < keyRowSeconds) == (answer == "during")
            }
            /// Whether the motion sent one resize, before the key row started moving.
            var resizedOnce: Bool { resizeSeconds.count == 1 && resizeSeconds[0] <= keyRowStartSeconds }
            var name: String { "\(screen) \(keyboard)" + (hardwareKeyboard ? " with a hardware keyboard" : "") }
        }

        let motions: [Motion]
        /// Each screen's motions that ran again because an answer missed its motion, and when it landed.
        let retries: [String]
    }
}

#if os(iOS)
extension AppBenchmark.Keyboard {
    /// One frame at 120 Hz.
    static let interval = 1.0 / 120
    /// How far the row may leave the key row's path: nothing the report's two places show.
    static let allowedDeparture = 0.005
    /// How many times a hide and show runs when an answer misses its motion, as a loaded runner can delay it. A row
    /// that leaves the key row's path never runs again.
    static let attempts = 3

    /// How long the server takes to answer each resize, so its answer lands partway through the keyboard's motion,
    /// which takes about half a second, or after it.
    static let answers = [("during", 150), ("after", 1_000)]

    @MainActor static func measure(on view: TerminalMetalView, probe: NativeInteractionProbe,
                                   reportURL: URL) async throws -> Self {
        var motions: [Motion] = [], retries: [String] = []
        // The mock server reads each Enter as its own message, so each waits a moment.
        func type(_ text: String) async throws {
            try probe.commit(text)
            try await Task.sleep(for: .milliseconds(50))
        }
        // The cursor's row on the screen. The drawing shows rows above it while the grid is shorter than the canvas.
        func cursorRow() -> Int? { view.snapshot.map { $0.cursorRow - view.viewport.offset } }
        for hardwareKeyboard in [false, true] {
            if hardwareKeyboard {
                // The agent quits back to the shell's screen, and the benchmark script connects a hardware keyboard.
                try await type("\u{03}")
                try await connectHardwareKeyboard(view, request: reportURL.appendingPathExtension("hardware-keyboard"))
            }
            guard let rows = view.gridSize?.rows else { throw Failure("The terminal has no grid for the keyboard motion.") }
            // Enough fresh prompts to push the first one into history, so the prompt sits on the last row. Then the
            // agent's page, whose input box sits above its footer.
            for _ in 0...rows { try await type("\n") }
            for (screen, row) in [("prompt", rows - 1), ("footer", rows - 3)] {
                if screen == "footer" {
                    try await type("agent")
                    try await type("\n")
                }
                for (answer, delay) in answers {
                    try await type("delay \(delay)")
                    try await type("\n")
                    for attempt in 1...attempts {
                        try await settle(view, until: "the cursor is on row \(row)") { cursorRow() == row }
                        var sampled = try await hideAndShow(view, screen: screen, answer: answer,
                                                            hardwareKeyboard: hardwareKeyboard)
                        if screen == "prompt", !hardwareKeyboard {
                            sampled += try await turnKeyRowOffAndOn(view, screen: screen, answer: answer)
                        }
                        let missed = sampled.filter { !$0.answerLanded }
                        guard attempt < attempts, !missed.isEmpty,
                              sampled.allSatisfy({ $0.largestDeparture <= allowedDeparture
                                  && $0.largestBlankAbove <= allowedDeparture && $0.resizedOnce }) else {
                            motions += sampled
                            break
                        }
                        let retry = "Ran the \(screen) motions" + (hardwareKeyboard ? " with a hardware keyboard" : "")
                            + " again with the answer \(answer), because it landed at "
                            + missed.map { "\(describe($0)) in the \($0.keyboard)" }.joined(separator: " and ") + "."
                        retries.append(retry)
                        FileHandle.standardOutput.write(Data((retry + "\n").utf8))
                    }
                }
            }
        }
        let departures = motions.filter { $0.largestDeparture > allowedDeparture }
        guard departures.isEmpty else {
            throw Failure("The row left the key row's path by " + departures.map {
                String(format: "%.2f pt", $0.largestDeparture) + " in the \($0.name), with the answer \($0.answer)"
            }.joined(separator: ", ") + ".")
        }
        let blanks = motions.filter { $0.largestBlankAbove > allowedDeparture }
        guard blanks.isEmpty else {
            throw Failure("An empty band opened above the terminal by " + blanks.map {
                String(format: "%.2f pt", $0.largestBlankAbove) + " in the \($0.name), with the answer \($0.answer)"
            }.joined(separator: ", ") + ".")
        }
        let resized = motions.filter { !$0.resizedOnce }
        guard resized.isEmpty else {
            throw Failure("Each motion must send one resize before the key row starts moving, but " + resized.map {
                "the \($0.name) with the answer \($0.answer) sent them at "
                    + ($0.resizeSeconds.isEmpty ? "none" : $0.resizeSeconds.map { String(format: "%.0f ms", $0 * 1_000) }
                        .joined(separator: ", "))
                    + String(format: " with the key row starting at %.0f ms", $0.keyRowStartSeconds * 1_000)
            }.joined(separator: ", ") + ".")
        }
        // The server answers on a timer, so a loaded machine can deliver the answer outside the motion it was for.
        let misplaced = motions.filter { !$0.answerLanded }
        try AppBenchmark.budget(misplaced.isEmpty, "The answer didn't land " + misplaced.map {
            let when = $0.holdsForLift && $0.answer == "during" ? "right after" : $0.answer
            return "\(when) the \($0.name), at \(describe($0))"
        }.joined(separator: ", ") + ", in \(attempts) tries each.")
        return Self(motions: motions, retries: retries)
    }

    private static func describe(_ motion: Motion) -> String {
        String(format: "%.0f ms of %.0f ms", motion.answerSeconds * 1_000, motion.keyRowSeconds * 1_000)
    }

    /// Asks the benchmark script to connect the simulator's hardware keyboard, by writing a request beside the report
    /// that the script removes once it has, and waits until the software keyboard has gone and the key row rests at
    /// the screen's bottom.
    @MainActor private static func connectHardwareKeyboard(_ view: TerminalMetalView, request: URL) async throws {
        guard let input = view.subviews.first(where: \.isFirstResponder), let accessory = input.inputAccessoryView else {
            throw Failure("The terminal's input isn't first responder with its key row before the hardware keyboard connects.")
        }
        try Data("on\n".utf8).write(to: request, options: .atomic)
        // The script gives the simulator two tries of 30 s each.
        let deadline = CACurrentMediaTime() + 90
        while FileManager.default.fileExists(atPath: request.path) {
            guard CACurrentMediaTime() < deadline else {
                throw Failure("The benchmark script didn't connect a hardware keyboard within 90 s.")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        try await settle(view, until: "the key row rests at the screen's bottom") {
            guard let window = accessory.window else { return false }
            return accessory.convert(accessory.bounds, to: window).maxY == window.bounds.maxY
        }
    }

    @MainActor private static func hideAndShow(_ view: TerminalMetalView, screen: String, answer: String,
                                               hardwareKeyboard: Bool) async throws -> [Motion] {
        guard let input = view.subviews.first(where: \.isFirstResponder), let accessory = input.inputAccessoryView else {
            throw Failure("The terminal's input isn't first responder with its key row before the keyboard hides.")
        }
        let hidden = try await sample(view, accessory: accessory) { _ = input.resignFirstResponder() }
        try await settle(view, until: "the input resigns") { !input.isFirstResponder }
        let shown = try await sample(view, accessory: accessory) { _ = view.focusInput() }
        try await settle(view, until: "the input is first responder") { input.isFirstResponder }
        return [motion(screen: screen, keyboard: "hide", hardwareKeyboard: hardwareKeyboard, answer: answer, sampled: hidden),
                motion(screen: screen, keyboard: "show", hardwareKeyboard: hardwareKeyboard, answer: answer, sampled: shown)]
    }

    /// The app turning the key row off over the software keyboard, which UIKit takes away at once, and then on,
    /// which UIKit raises from the keyboard's top. Turning it off has no motion for the answer to land in, so it's
    /// sampled only with the answer after, and the row must drop in the frame the key row leaves.
    @MainActor private static func turnKeyRowOffAndOn(_ view: TerminalMetalView, screen: String,
                                                      answer: String) async throws -> [Motion] {
        guard let input = view.subviews.first(where: \.isFirstResponder), let accessory = input.inputAccessoryView,
              let window = accessory.window, let scene = window.windowScene?.coordinateSpace,
              let rows = view.gridSize?.rows else {
            throw Failure("The key row isn't over the software keyboard before the app turns it off.")
        }
        // The key row sits on the keyboard, so its bottom is the keyboard's top.
        let keyboardTop = window.convert(accessory.convert(accessory.bounds, to: window), to: scene).maxY
        var motions: [Motion] = []
        if answer == "after" {
            let hidden = try await sample(view, accessory: accessory, keyboardTop: keyboardTop) { view.showsKeyRow = false }
            motions.append(motion(screen: screen, keyboard: "key row off", hardwareKeyboard: false, answer: answer,
                                  sampled: hidden))
        } else {
            view.showsKeyRow = false
        }
        try await settle(view, until: "the terminal shows the grid the key row's leaving published") {
            accessory.window == nil && view.gridSize?.rows != rows && view.snapshot?.size == view.gridSize
        }
        let shown = try await sample(view, accessory: accessory, keyboardTop: keyboardTop) { view.showsKeyRow = true }
        motions.append(motion(screen: screen, keyboard: "key row on", hardwareKeyboard: false, answer: answer, sampled: shown))
        return motions
    }

    /// Samples from the change until the key row has moved and the drawing shows the grid the change published,
    /// and then the key row, the row and the grid have been still for 100 ms. At the first frame the key row has
    /// moved, the terminal and the views around it lay out again. While the key row is out of the keyboard's window
    /// it's at the screen's bottom, or at the keyboard's top when the app turns it on or off over the keyboard.
    /// Returns the frames and the seconds from the change until each grid the terminal published.
    @MainActor private static func sample(_ view: TerminalMetalView, accessory: UIView, keyboardTop: Double? = nil,
                                          change: () -> Void) async throws -> (frames: [Frame], resizes: [Double]) {
        guard let window = view.window, let rows = view.gridSize?.rows, let screen = view.viewport.source,
              let rect = view.cursorCellFrameInWindow.map({ view.convert($0, from: window) }) else {
            throw Failure("The cursor isn't on screen before the keyboard moves.")
        }
        let sampler = Sampler(view: view, row: rect, screen: screen, accessory: accessory, keyboardTop: keyboardTop)
        // UIKit can take the key row out of its window in a turn of the run loop before the timer fires in it, and
        // the screen shows that only with the turn's other changes, once Core Animation commits them as the run loop
        // is about to wait. So the frames are read just after that commit, which runs at order 2,000,000, and the
        // timer wakes the run loop 120 times a second.
        let committed = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue, true, 2_000_001
        ) { _, _ in
            MainActor.assumeIsolated { sampler.record() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), committed, .commonModes)
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { sampler.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        let submitted = view.onFrameSubmitted
        view.onFrameSubmitted = { time, size, cells in
            submitted?(time, size, cells)
            if let size { sampler.submit(size, cells) }
        }
        let published = view.onGridSizeChange
        view.onGridSizeChange = { size in
            sampler.resizes.append(CACurrentMediaTime() - sampler.start)
            published?(size)
        }
        window.layer.addSublayer(sampler.marker)
        defer {
            timer.invalidate()
            CFRunLoopObserverInvalidate(committed)
            view.onFrameSubmitted = submitted
            view.onGridSizeChange = published
            sampler.marker.removeFromSuperlayer()
        }
        sampler.start = CACurrentMediaTime()
        change()
        let deadline = CACurrentMediaTime() + AppBenchmark.hangLimit(4)
        while true {
            try await Task.sleep(for: .milliseconds(20))
            let frames = sampler.frames
            if let first = frames.first, let last = frames.last, last.keyRowTop != first.keyRowTop,
               let grid = view.gridSize?.rows, grid != rows, last.rows == grid,
               let moving = frames.last(where: { ($0.keyRowTop, $0.rowBottom, $0.rows) != (last.keyRowTop, last.rowBottom, last.rows) }),
               let still = frames.first(where: { $0.time > moving.time }), last.time - still.time >= 0.1 { break }
            guard CACurrentMediaTime() < deadline else {
                let ends = frames.suffix(6).map { String(format: "%.1f/%.1f/%d", $0.keyRowTop, $0.rowBottom, $0.rows) }
                let span = (frames.last?.time ?? 0) - (frames.first?.time ?? 0)
                let limit = Int(AppBenchmark.hangLimit(4))
                throw Failure("The key row, the row and the grid didn't come to rest within \(limit) s, with \(rows) rows "
                              + "before and \(view.gridSize.map { "\($0.rows)" } ?? "none") published: \(frames.count) "
                              + "frames over " + String(format: "%.2f s", span) + " from \(sampler.ticks) ticks, ending "
                              + ends.joined(separator: ", ") + ".")
            }
        }
        let rested = CACurrentMediaTime() - sampler.start
        try AppBenchmark.budget(rested <= 4, String(format: "The key row, the row and the grid came to rest after %.1f s, past 4 s.", rested))
        return (sampler.frames, sampler.resizes)
    }

    /// Reads the key row and the followed row from the presented layers, which carry the keyboard's
    /// animation and the lift's, and finds the row in the grid the last submitted frame drew.
    @MainActor private final class Sampler {
        let view: TerminalMetalView
        /// The cursor's row and the first drawn row's top in the terminal view's own coordinates, and the screen
        /// it's on, before the change.
        let row: CGRect
        let initialTop: CGFloat
        let screen: Terminal.Snapshot
        let accessory: UIView
        /// Where the key row is while it's out of the keyboard's window, in scene points.
        let keyboardTop: Double?
        /// The screen the presented frame drew and where its cells sit, in pixels.
        var drawn: (size: Terminal.Size, cells: CGRect)?
        /// Frames submitted since that present with Core Animation's transaction, and how many there have been.
        var submitted: [(number: Int, size: Terminal.Size, cells: CGRect)] = []
        var count = 0
        /// An empty layer that each of those frames moves to its number in its transaction. The presented layers
        /// show a transaction only some time after it commits, so the marker's presented place says which of those
        /// frames the presented lift goes with.
        let marker = CALayer()
        var start = CACurrentMediaTime()
        var frames: [Frame] = []
        /// Seconds from the change until each grid the terminal published.
        var resizes: [Double] = []
        var ticks = 0
        var laidOut = false

        init(view: TerminalMetalView, row: CGRect, screen: Terminal.Snapshot, accessory: UIView, keyboardTop: Double?) {
            self.view = view
            self.row = row
            self.initialTop = row.minY - CGFloat(view.viewport.offset + screen.cursorRow) * row.height
            self.screen = screen
            self.accessory = accessory
            self.keyboardTop = keyboardTop
        }

        func submit(_ size: Terminal.Size, _ cells: CGRect) {
            // A frame that presents on its own can reach the screen before the transaction that changes the lift
            // with it commits, so it's recorded now, with the lift still presented.
            guard view.presentsWithTransaction else {
                drawn = (size, cells)
                submitted.removeAll()
                record()
                return
            }
            count += 1
            submitted.append((count, size, cells))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            marker.position.y = CGFloat(count)
            CATransaction.commit()
        }

        /// The row where the presented frame drew it. The resize moves it up by the rows it moves into history. A
        /// full-screen program's page keeps none of them above its screen, so when the answer lands the drawing
        /// and the lift both change by them, and the row's place in the view's own coordinates with them.
        var drawnRow: CGRect {
            guard let (size, cells) = drawn, size.rows > 0 else { return row }
            let cursorRow = screen.cursorRow
            let index = size.rows == screen.size.rows ? cursorRow : cursorRow - screen.rowsIntoHistory(resizingTo: size.rows)
            let (scale, height) = (view.traitCollection.displayScale, cells.height / CGFloat(size.rows))
            return CGRect(x: row.minX, y: (cells.minY + CGFloat(index) * height) / scale,
                          width: row.width, height: height / scale)
        }

        func tick() {
            ticks += 1
            // Only the timer lays out, because a layout inside the view's drawing could draw again.
            if !laidOut, let window = view.window, let first = frames.first, frames.last?.keyRowTop != first.keyRowTop {
                laidOut = true
                for ancestor in sequence(first: view as UIView, next: \.superview) { ancestor.setNeedsLayout() }
                window.layoutIfNeeded()
            }
        }

        /// Adds a frame with what the layers present now.
        func record() {
            guard let window = view.window, let scene = window.windowScene?.coordinateSpace else { return }
            func presented(_ layer: CALayer, _ rect: CGRect, in window: UIWindow) -> CGRect {
                let shown = layer.presentation() ?? layer
                return window.convert(shown.convert(rect, to: window.layer.presentation() ?? window.layer), to: scene)
            }
            let presentedFrame = Int((marker.presentation() ?? marker).position.y)
            while let next = submitted.first, next.number <= presentedFrame {
                drawn = (next.size, next.cells)
                submitted.removeFirst()
            }
            // What the key row covers ends at the screen's bottom, and UIKit takes the key row out of the
            // keyboard's window once it has left the screen.
            let bottom = scene.bounds.maxY
            let keyRowTop = accessory.window.map { min(bottom, presented(accessory.layer, accessory.bounds, in: $0).minY) }
            // The drawing's row 0 sits at initialTop (the top padding), above any history rows drawn above the
            // screen; a positive offset below the clip's top is an empty band above the terminal.
            let drawnTop = presented(view.layer, CGRect(x: row.minX, y: initialTop, width: row.width, height: 0), in: window).minY
            let clipTop = view.superview.map { presented($0.layer, $0.bounds, in: window).minY } ?? drawnTop
            frames.append(Frame(time: CACurrentMediaTime() - start,
                                keyRowTop: keyRowTop ?? keyboardTop ?? bottom,
                                rowBottom: presented(view.layer, drawnRow, in: window).maxY,
                                blankAbove: max(0, drawnTop - clipTop),
                                rows: drawn?.size.rows ?? screen.size.rows))
        }
    }

    private static func motion(screen: String, keyboard: String, hardwareKeyboard: Bool, answer: String,
                               sampled: (frames: [Frame], resizes: [Double])) -> Motion {
        let frames = sampled.frames
        let start = frames.first, end = frames.last
        let departures = frames.map { frame in
            guard let start, let end, end.keyRowTop != start.keyRowTop else { return 0.0 }
            let fraction = (frame.keyRowTop - start.keyRowTop) / (end.keyRowTop - start.keyRowTop)
            return abs(frame.rowBottom - (start.rowBottom + fraction * (end.rowBottom - start.rowBottom)))
        }
        // The first frame of the rest that ends each.
        func rest(_ moved: (Frame) -> Bool) -> Double {
            guard let index = frames.lastIndex(where: moved) else { return frames.first?.time ?? 0 }
            return frames[min(index + 1, frames.count - 1)].time
        }
        return Motion(screen: screen, keyboard: keyboard, hardwareKeyboard: hardwareKeyboard, answer: answer, frames: frames,
                      keyRowStartSeconds: frames.first { $0.keyRowTop != start?.keyRowTop }?.time ?? 0,
                      keyRowSeconds: rest { $0.keyRowTop != end?.keyRowTop },
                      answerSeconds: rest { $0.rows != end?.rows }, resizeSeconds: sampled.resizes,
                      gapAtStart: start?.gap ?? 0, gapAtEnd: end?.gap ?? 0, largestDeparture: departures.max() ?? 0,
                      largestOverlap: max(0, -(frames.map(\.gap).min() ?? 0)),
                      largestBlankAbove: frames.map(\.blankAbove).max() ?? 0)
    }

    /// Waits until the condition holds and the view has stopped moving for 300 ms.
    @MainActor private static func settle(_ view: TerminalMetalView, until condition: String,
                                          _ ready: () -> Bool) async throws {
        let start = CACurrentMediaTime()
        let deadline = start + AppBenchmark.hangLimit(15)
        var last = view.cursorCellFrameInWindow
        var since = CACurrentMediaTime()
        while true {
            try await Task.sleep(for: .milliseconds(20))
            let now = CACurrentMediaTime()
            let next = view.cursorCellFrameInWindow
            let moved = next != last, animations = view.layer.animationKeys() ?? []
            if moved || !ready() || !animations.isEmpty {
                last = next
                since = now
            } else if now - since >= 0.3 {
                return try AppBenchmark.budget(now - start <= 15,
                                  String(format: "The terminal settled until %@ after %.1f s, past 15 s.", condition, now - start))
            }
            guard now < deadline else {
                let state = [ready() ? nil : "waiting until \(condition)", moved ? "with the cursor moving" : nil,
                             animations.isEmpty ? nil : "animating \(animations.joined(separator: ", "))"]
                let limit = Int(AppBenchmark.hangLimit(15))
                throw Failure("The terminal didn't settle within \(limit) s, " + state.compactMap { $0 }.joined(separator: ", ")
                              + ", with the cursor at " + (view.snapshot.map {
                                  "row \($0.cursorRow) of \($0.size.rows), \(view.viewport.offset) rows above the screen"
                              } ?? "no row") + ".")
            }
        }
    }
}
#endif
