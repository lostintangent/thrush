#if os(iOS)
import QuartzCore
import Thrush
import UIKit
#endif

extension AppBenchmark {
    /// The keyboard hiding and rising under a prompt on the last row and under an agent's footer, with the
    /// server's answer to the resize landing partway through the motion and after it, sampled at 120 Hz from
    /// what Core Animation presents. The cursor's row must cover the same fraction of its way as the key row
    /// at every frame, even when the views around the terminal lay out again partway through, as output arriving
    /// makes them, and the answer must move nothing.
    struct Keyboard: Encodable {
        struct Frame: Encodable {
            /// Seconds since the keyboard's change.
            let time: Double
            /// The key row's top and the bottom of the cursor's row before the change, in scene points.
            let keyRowTop: Double
            let rowBottom: Double
            /// The rows of the grid the drawing shows.
            let rows: Int
            var gap: Double { keyRowTop - rowBottom }
        }

        struct Motion: Encodable {
            let screen: String
            let keyboard: String
            /// When the server's answer lands: during the motion or after it.
            let answer: String
            let frames: [Frame]
            /// Seconds from the change until the key row comes to rest, and until the drawing shows the new grid.
            let keyRowSeconds: Double
            let answerSeconds: Double
            let gapAtStart: Double
            let gapAtEnd: Double
            /// The farthest the row gets from where riding the key row puts it, the same fraction of the way from
            /// its start to its end as the key row has come.
            let largestDeparture: Double
            /// How far the row ever went under the key row.
            let largestOverlap: Double
            /// Whether the answer landed in the motion it was meant for, or after it.
            var answerLanded: Bool { (answerSeconds < keyRowSeconds) == (answer == "during") }
        }

        let motions: [Motion]
        /// Each hide and show that ran again because an answer missed the motion it was meant for, and when it landed.
        let retries: [String]
    }
}

#if os(iOS)
extension AppBenchmark.Keyboard {
    /// One frame at 120 Hz.
    static let interval = 1.0 / 120
    /// How far the row may leave the key row's path, well under the key row's 60 pt height.
    static let allowedDeparture = 4.0
    /// How many times a hide and show runs when an answer misses its motion, as a loaded runner can delay it. A row
    /// that leaves the key row's path never runs again.
    static let attempts = 3

    /// How long the server takes to answer each resize, so its answer lands partway through the keyboard's motion,
    /// which takes about half a second, or after it.
    static let answers = [("during", 150), ("after", 1_000)]

    @MainActor static func measure(on view: TerminalMetalView, probe: NativeInteractionProbe) async throws -> Self {
        guard let rows = view.gridSize?.rows else { throw Failure("The terminal has no grid for the keyboard motion.") }
        var motions: [Motion] = [], retries: [String] = []
        // The mock server reads each Enter as its own message, so each waits a moment.
        func type(_ text: String) async throws {
            try probe.commit(text)
            try await Task.sleep(for: .milliseconds(50))
        }
        // The cursor's row on the screen. The drawing shows rows above it while the grid is shorter than the canvas.
        func cursorRow() -> Int? { view.snapshot.map { $0.cursorRow - view.viewport.offset } }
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
                    try await settle(view) { cursorRow() == row }
                    let pair = try await hideAndShow(view, screen: screen, answer: answer)
                    let missed = pair.filter { !$0.answerLanded }
                    guard attempt < attempts, !missed.isEmpty,
                          pair.allSatisfy({ $0.largestDeparture <= allowedDeparture }) else {
                        motions += pair
                        break
                    }
                    let retry = "Ran the \(screen) hide and show again with the answer \(answer), because it landed at "
                        + missed.map { "\(describe($0)) in the \($0.keyboard)" }.joined(separator: " and ") + "."
                    retries.append(retry)
                    FileHandle.standardOutput.write(Data((retry + "\n").utf8))
                }
            }
        }
        let departures = motions.filter { $0.largestDeparture > allowedDeparture }
        guard departures.isEmpty else {
            throw Failure("The row left the key row's path by " + departures.map {
                String(format: "%.1f pt", $0.largestDeparture) + " in the \($0.screen) \($0.keyboard) with the answer \($0.answer)"
            }.joined(separator: ", ") + ".")
        }
        let misplaced = motions.filter { !$0.answerLanded }
        guard misplaced.isEmpty else {
            throw Failure("The answer didn't land " + misplaced.map {
                "\($0.answer) the \($0.screen) \($0.keyboard), at \(describe($0))"
            }.joined(separator: ", ") + ", in \(attempts) tries each.")
        }
        return Self(motions: motions, retries: retries)
    }

    private static func describe(_ motion: Motion) -> String {
        String(format: "%.0f ms of %.0f ms", motion.answerSeconds * 1_000, motion.keyRowSeconds * 1_000)
    }

    @MainActor private static func hideAndShow(_ view: TerminalMetalView, screen: String,
                                               answer: String) async throws -> [Motion] {
        guard let input = view.subviews.first(where: \.isFirstResponder), let accessory = input.inputAccessoryView else {
            throw Failure("The terminal's input isn't first responder with its key row before the keyboard hides.")
        }
        let hidden = try await sample(view, accessory: accessory) { _ = input.resignFirstResponder() }
        try await settle(view) { !input.isFirstResponder }
        let shown = try await sample(view, accessory: accessory) { _ = view.focusInput() }
        try await settle(view) { input.isFirstResponder }
        return [motion(screen: screen, keyboard: "hide", answer: answer, frames: hidden),
                motion(screen: screen, keyboard: "show", answer: answer, frames: shown)]
    }

    /// Samples from the change until the key row has moved and the drawing shows the grid the change published,
    /// and then the key row, the row and the grid have been still for 100 ms. At the first frame the key row has
    /// moved, the terminal and the views around it lay out again.
    @MainActor private static func sample(_ view: TerminalMetalView, accessory: UIView,
                                          change: () -> Void) async throws -> [Frame] {
        guard let window = view.window, let rows = view.gridSize?.rows, let screen = view.viewport.source,
              let rect = view.cursorCellFrameInWindow.map({ view.convert($0, from: window) }) else {
            throw Failure("The cursor isn't on screen before the keyboard moves.")
        }
        let sampler = Sampler(view: view, row: rect, screen: screen, accessory: accessory)
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { sampler.sample() }
        }
        RunLoop.main.add(timer, forMode: .common)
        let submitted = view.onFrameSubmitted
        view.onFrameSubmitted = { time, size, cells in
            submitted?(time, size, cells)
            if let size { sampler.submit(size, cells) }
        }
        window.layer.addSublayer(sampler.marker)
        defer {
            timer.invalidate()
            view.onFrameSubmitted = submitted
            sampler.marker.removeFromSuperlayer()
        }
        sampler.start = CACurrentMediaTime()
        change()
        let deadline = CACurrentMediaTime() + 4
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
                throw Failure("The key row, the row and the grid didn't come to rest within 4 s, with \(rows) rows "
                              + "before and \(view.gridSize.map { "\($0.rows)" } ?? "none") published: \(frames.count) "
                              + "frames over " + String(format: "%.2f s", span) + " from \(sampler.ticks) ticks, ending "
                              + ends.joined(separator: ", ") + ".")
            }
        }
        return sampler.frames
    }

    /// Reads the key row and the followed row from the presented layers, which carry the keyboard's
    /// animation and the lift's, and finds the row in the grid the last submitted frame drew.
    @MainActor private final class Sampler {
        let view: TerminalMetalView
        /// The cursor's row in the terminal view's own coordinates, and the screen it's on, before the change.
        let row: CGRect
        let screen: Terminal.Snapshot
        let accessory: UIView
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
        var ticks = 0
        var laidOut = false

        init(view: TerminalMetalView, row: CGRect, screen: Terminal.Snapshot, accessory: UIView) {
            self.view = view
            self.row = row
            self.screen = screen
            self.accessory = accessory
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

        func sample() {
            ticks += 1
            record()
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
            frames.append(Frame(time: CACurrentMediaTime() - start, keyRowTop: keyRowTop ?? bottom,
                                rowBottom: presented(view.layer, drawnRow, in: window).maxY,
                                rows: drawn?.size.rows ?? screen.size.rows))
        }
    }

    private static func motion(screen: String, keyboard: String, answer: String, frames: [Frame]) -> Motion {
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
        return Motion(screen: screen, keyboard: keyboard, answer: answer, frames: frames,
                      keyRowSeconds: rest { $0.keyRowTop != end?.keyRowTop },
                      answerSeconds: rest { $0.rows != end?.rows }, gapAtStart: start?.gap ?? 0,
                      gapAtEnd: end?.gap ?? 0, largestDeparture: departures.max() ?? 0,
                      largestOverlap: max(0, -(frames.map(\.gap).min() ?? 0)))
    }

    /// Waits until the condition holds and the view has stopped moving for 300 ms.
    @MainActor private static func settle(_ view: TerminalMetalView, until ready: () -> Bool) async throws {
        let deadline = CACurrentMediaTime() + 15
        var last = view.cursorCellFrameInWindow
        var since = CACurrentMediaTime()
        while true {
            try await Task.sleep(for: .milliseconds(20))
            let now = CACurrentMediaTime()
            let next = view.cursorCellFrameInWindow
            if next != last || !ready() || view.layer.animationKeys()?.isEmpty == false {
                last = next
                since = now
            } else if now - since >= 0.3 { return }
            guard now < deadline else {
                throw Failure("The terminal didn't settle within 15 s, with the cursor at "
                              + "\(view.snapshot.map { "row \($0.cursorRow)" } ?? "no row").")
            }
        }
    }
}
#endif
