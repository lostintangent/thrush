#if os(iOS)
import QuartzCore
import Thrush
import UIKit
#endif

extension AppBenchmark {
    /// The keyboard hiding and rising under a prompt on the last row and under an agent's footer, sampled at
    /// 120 Hz from what Core Animation presents. The row the latest keeps in view must ride the key row's top
    /// edge, never under it, with no step between frames that the key row doesn't take too.
    struct Keyboard: Encodable {
        struct Frame: Encodable {
            let time: Double
            /// The key row's top and the bottom of the row the latest keeps in view, in scene points.
            let keyRowTop: Double
            let rowBottom: Double
            var gap: Double { keyRowTop - rowBottom }
        }

        struct Motion: Encodable {
            let screen: String
            let keyboard: String
            let frames: [Frame]
            let gapAtStart: Double
            let gapAtEnd: Double
            /// The largest change in the gap between two consecutive frames, and how far apart they were.
            let largestGapChange: Double
            let largestGapChangeSeconds: Double
            /// How far the row ever went under the key row.
            let largestOverlap: Double
        }

        let motions: [Motion]
    }
}

#if os(iOS)
extension AppBenchmark.Keyboard {
    /// One frame at 120 Hz.
    static let interval = 1.0 / 120

    @MainActor static func measure(on view: TerminalMetalView, probe: NativeInteractionProbe) async throws -> Self {
        guard let rows = view.gridSize?.rows else { throw Failure("The terminal has no grid for the keyboard motion.") }
        var motions: [Motion] = []
        // The mock server reads each Enter as its own message, so each waits a moment.
        func type(_ text: String) async throws {
            try probe.commit(text)
            try await Task.sleep(for: .milliseconds(50))
        }
        // Enough fresh prompts to push the first one into history, so the prompt sits on the last row.
        for _ in 0...rows { try await type("\n") }
        try await settle(view) { view.snapshot?.cursorRow == rows - 1 }
        motions += try await hideAndShow(view, screen: "prompt") { view.cursorCellFrameInWindow }
        try await type("agent")
        try await type("\n")
        try await settle(view) { view.snapshot?.cursorRow == rows - 3 }
        motions += try await hideAndShow(view, screen: "footer") { view.cellFrameInWindow(row: rows - 1, column: 0) }
        return Self(motions: motions)
    }

    @MainActor private static func hideAndShow(_ view: TerminalMetalView, screen: String,
                                               row: () -> CGRect?) async throws -> [Motion] {
        guard let input = view.subviews.first(where: \.isFirstResponder), let accessory = input.inputAccessoryView else {
            throw Failure("The terminal's input isn't first responder with its key row before the keyboard hides.")
        }
        let hidden = try await sample(view, accessory: accessory, row: row) { _ = input.resignFirstResponder() }
        try await settle(view) { !input.isFirstResponder }
        let shown = try await sample(view, accessory: accessory, row: row) { _ = view.focusInput() }
        try await settle(view) { input.isFirstResponder }
        return [motion(screen: screen, keyboard: "hide", frames: hidden),
                motion(screen: screen, keyboard: "show", frames: shown)]
    }

    /// Samples from the change until the key row has moved and then been still for 100 ms.
    @MainActor private static func sample(_ view: TerminalMetalView, accessory: UIView, row: () -> CGRect?,
                                          change: () -> Void) async throws -> [Frame] {
        guard let window = view.window, let rect = row().map({ view.convert($0, from: window) }) else {
            throw Failure("The row to follow isn't on screen before the keyboard moves.")
        }
        let sampler = Sampler(view: view, row: rect, accessory: accessory)
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { sampler.sample() }
        }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }
        change()
        let deadline = CACurrentMediaTime() + 3
        while true {
            try await Task.sleep(for: .milliseconds(20))
            let frames = sampler.frames
            if let first = frames.first, let last = frames.last, last.keyRowTop != first.keyRowTop,
               let still = frames.last(where: { $0.keyRowTop != last.keyRowTop }).flatMap({ moving in
                   frames.first { $0.time > moving.time }
               }), last.time - still.time >= 0.1 { break }
            guard CACurrentMediaTime() < deadline else {
                let tops = frames.suffix(6).map { String(format: "%.1f", $0.keyRowTop) }.joined(separator: ", ")
                let span = (frames.last?.time ?? 0) - (frames.first?.time ?? 0)
                throw Failure("The key row didn't come to rest within 3 s: \(frames.count) frames over "
                              + String(format: "%.2f s", span) + " from \(sampler.ticks) ticks, ending \(tops).")
            }
        }
        return sampler.frames
    }

    /// Reads the key row and the followed row from the presented layers, which carry the keyboard's
    /// animation and the lift's. The row's rectangle is in the terminal view's own coordinates.
    @MainActor private final class Sampler {
        let view: TerminalMetalView
        let row: CGRect
        let accessory: UIView
        var frames: [Frame] = []
        var ticks = 0

        init(view: TerminalMetalView, row: CGRect, accessory: UIView) {
            self.view = view
            self.row = row
            self.accessory = accessory
        }

        func sample() {
            ticks += 1
            guard let window = view.window, let scene = window.windowScene?.coordinateSpace else { return }
            func presented(_ layer: CALayer, _ rect: CGRect, in window: UIWindow) -> CGRect {
                let shown = layer.presentation() ?? layer
                return window.convert(shown.convert(rect, to: window.layer.presentation() ?? window.layer), to: scene)
            }
            // What the key row covers ends at the screen's bottom, and UIKit takes the key row out of the
            // keyboard's window once it has left the screen.
            let bottom = scene.bounds.maxY
            let keyRowTop = accessory.window.map { min(bottom, presented(accessory.layer, accessory.bounds, in: $0).minY) }
            frames.append(Frame(time: CACurrentMediaTime(), keyRowTop: keyRowTop ?? bottom,
                                rowBottom: presented(view.layer, row, in: window).maxY))
        }
    }

    private static func motion(screen: String, keyboard: String, frames: [Frame]) -> Motion {
        let steps = zip(frames, frames.dropFirst()).map { (abs($1.gap - $0.gap), $1.time - $0.time) }
        let largest = steps.max { $0.0 < $1.0 } ?? (0, 0)
        return Motion(screen: screen, keyboard: keyboard, frames: frames, gapAtStart: frames.first?.gap ?? 0,
                      gapAtEnd: frames.last?.gap ?? 0, largestGapChange: largest.0, largestGapChangeSeconds: largest.1,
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
