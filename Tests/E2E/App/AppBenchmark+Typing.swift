import Foundation
import QuartzCore
import Thrush
#if os(iOS)
import UIKit
#endif

extension AppBenchmark {
    struct Key: Encodable {
        let key: String
        let keyAt: Double
        let sentAt: Double
        var frame: FrameMeasurement
    }

    struct Typing: Encodable {
        let keys: [Key]
        let unpresented: Int
        let keyToSendP95Milliseconds: Double?
        let keyToReceiptP95Milliseconds: Double?
        let receiptToPresentationP95Milliseconds: Double?
        let keyToVisibleEchoP95Milliseconds: Double?
        let overTwoDisplayIntervals: Int

        /// Types one key at a time into the sample's window. The mock server echoes each one, and the
        /// next key waits until the frame that draws the echo has completed. On iPhone a UI test runner
        /// taps each key on the software keyboard, and the key's time is when UIKit puts it in the input.
        @MainActor static func measure(on view: TerminalMetalView, session: TerminalSession, frames: RenderFrameObservations,
                            interval: Double, reportURL: URL) async throws -> Typing {
            let writes = InputWrites()
            await session.actor.trace(with: writes)
            guard view.focusInput() else { throw Failure("The terminal couldn't take input focus for typing.") }
            let probe = try NativeInteractionProbe(view: view)
            try await settle(view)
            #if os(iOS)
            let taps = KeyboardTaps(probe: probe, request: reportURL.appendingPathExtension("key"))
            defer { taps.stop() }
            #endif
            var keys: [Key] = []
            var typed = ""
            for key in "abcdefghijklmnopqrst".map(String.init) {
                typed += key
                writes.latest = nil
                let submissions = view.submissionCount
                #if os(iOS)
                // The runner takes a while to start, so the first key can wait for it, and for one more start after
                // the Mac stalled, which waits up to 300 s for it to answer (HOST_LIMIT in Tests/E2E/harness.py).
                let keyAt = try await taps.tap(key, within: keys.isEmpty ? 900 : 60)
                #else
                let keyAt = CACurrentMediaTime()
                try probe.commit(key)
                #endif
                let generation = try await echo(of: typed, on: view, probe: probe, writes: writes, after: keyAt)
                let frame = try await frames.frame(for: "key \(key)", generation: generation, after: keyAt,
                                                   initialSubmissions: submissions)
                guard let sentAt = writes.latest, let receivedAt = frame.receivedAt,
                      keyAt <= sentAt, sentAt <= receivedAt, receivedAt <= frame.submittedAt else {
                    throw Failure("Key \(key) went out of order: pressed at \(keyAt), sent at \(writes.latest.map { "\($0)" } ?? "never"), "
                                  + "received at \(frame.receivedAt.map { "\($0)" } ?? "never"), submitted at \(frame.submittedAt).")
                }
                keys.append(Key(key: key, keyAt: keyAt, sentAt: sentAt, frame: frame))
            }
            #if os(iOS)
            try taps.checkNoneUnrequested()
            #endif
            for index in keys.indices { keys[index].frame = try frames.presented(keys[index].frame) }
            let receipts = keys.map { $0.frame.receivedAt! }
            let presented = keys.filter { $0.frame.presentedTime != nil }
            let echoes = presented.map { $0.frame.presentedTime! - $0.frame.receivedAt! }
            return Typing(keys: keys, unpresented: keys.count - presented.count,
                          keyToSendP95Milliseconds: p95(keys.map { $0.sentAt - $0.keyAt }),
                          keyToReceiptP95Milliseconds: p95(zip(keys, receipts).map { $1 - $0.keyAt }),
                          receiptToPresentationP95Milliseconds: p95(echoes),
                          keyToVisibleEchoP95Milliseconds: p95(presented.map { $0.frame.presentedTime! - $0.keyAt }),
                          overTwoDisplayIntervals: echoes.filter { $0 > 2 * interval }.count)
        }

        /// Waits until focusing the input has stopped moving the layout and the screen has taken the grid
        /// it settled on. Otherwise the keyboard's lift can land between an echo and the frame that draws it.
        @MainActor private static func settle(_ view: TerminalMetalView) async throws {
            struct Layout: Equatable {
                var frame: CGRect
                var keyboard: CGRect?
                var grid, screen: Terminal.Size?
                var generation: UInt64?
                var ready: Bool
            }
            func layout() -> Layout {
                let frame = view.convert(view.bounds, to: nil)
                var ready = view.gridSize != nil && view.gridSize == view.snapshot?.size
                #if os(iOS)
                // Once the keyboard has risen, the grid fits the canvas above it, so the cursor shows above the key row.
                var keyboard: CGRect?
                if let root = view.window?.rootViewController?.viewIfLoaded,
                   root.keyboardLayoutGuide.layoutFrame.height > root.safeAreaInsets.bottom + 1 {
                    keyboard = root.convert(root.keyboardLayoutGuide.layoutFrame, to: nil)
                }
                let cursor = view.cursorCellFrameInWindow
                ready = ready && keyboard.map { cursor.map(\.maxY) ?? 0 <= $0.minY + 1 } == true
                #else
                let keyboard: CGRect? = nil
                #endif
                return Layout(frame: frame, keyboard: keyboard, grid: view.gridSize, screen: view.snapshot?.size,
                              generation: view.snapshot?.generation, ready: ready)
            }
            let start = CACurrentMediaTime()
            let deadline = start + hangLimit(30)
            var last = layout()
            var unchangedSince = CACurrentMediaTime()
            var checks = 0
            while true {
                try await Task.sleep(for: .milliseconds(20))
                let now = CACurrentMediaTime()
                let next = layout()
                if next != last || !next.ready {
                    last = next
                    unchangedSince = now
                    checks = 0
                } else {
                    // A stalled main thread can't stand in for watching the layout hold still.
                    checks += 1
                    if checks >= 10, now - unchangedSince >= 0.3 {
                        return try budget(now - start <= 30, String(format: "The layout settled %.1f s after focusing the terminal, past 30 s.", now - start))
                    }
                }
                guard now < deadline else {
                    func describe(_ size: Terminal.Size?) -> String { size.map { "\($0.columns)×\($0.rows)" } ?? "none" }
                    let cursor = view.cursorCellFrameInWindow.map { "\($0.maxY)" } ?? "hidden"
                    let edge = next.keyboard.map { "keyboard top \($0.minY), cursor bottom \(cursor)" } ?? "no keyboard"
                    throw Failure("The layout didn't settle within \(Int(hangLimit(30))) s of focusing the terminal: \(edge), "
                                  + "grid \(describe(next.grid)), screen \(describe(next.screen)).")
                }
            }
        }

        /// Waits for the screen to end with every typed key, and returns the generation that shows them.
        @MainActor private static func echo(of typed: String, on view: TerminalMetalView, probe: NativeInteractionProbe,
                                 writes: InputWrites, after keyAt: Double) async throws -> UInt64 {
            while true {
                // A write that began before the key belongs to the previous one.
                if let sentAt = writes.latest, sentAt >= keyAt, let shown = view.snapshot,
                   probe.accessibleText.trimmingCharacters(in: .newlines).hasSuffix(typed) {
                    let seconds = CACurrentMediaTime() - keyAt
                    try budget(seconds <= 10, String(format: "Key %@ echoed after %.1f s, past 10 s.", String(typed.suffix(1)), seconds))
                    return shown.generation
                }
                guard CACurrentMediaTime() < keyAt + hangLimit(10) else {
                    let sent = writes.latest.map { $0 >= keyAt } ?? false
                    throw Failure("Key \(typed.suffix(1)) \(sent ? "never echoed" : "never left the socket") within \(Int(hangLimit(10))) s. "
                                  + "The screen ends with \(String(probe.accessibleText.suffix(40)).debugDescription).")
                }
                try await Task.sleep(for: .milliseconds(2))
            }
        }
    }

    /// Hears the moment each input write begins on the session's socket.
    @MainActor
    private final class InputWrites: WebSocketFrameTrace {
        var latest: Double?

        nonisolated func observe(_ event: String, attachment: Int, message: URLSessionWebSocketTask.Message?,
                                 note: String?, stale: Bool?, closeCode: Int?, received: Int?) {
            guard event == "input-write" else { return }
            let time = CACurrentMediaTime()
            Task { @MainActor in self.latest = time }
        }
    }

    #if os(iOS)
    /// Asks the UI test runner to tap one key at a time, and hears the moment UIKit puts each in the input,
    /// before the terminal sends it. The runner reads each request beside the report and stops when it's removed.
    @MainActor
    private final class KeyboardTaps {
        private let request: URL
        private var observer: (any NSObjectProtocol)?
        private var arrivals: [(text: String, at: Double)] = []
        private var requested = 0

        init(probe: NativeInteractionProbe, request: URL) {
            self.request = request
            observer = probe.observeEdits { [weak self] text in
                self?.arrivals.append((text, CACurrentMediaTime()))
            }
        }

        /// Returns when UIKit put the tapped key in the input.
        func tap(_ key: String, within seconds: Double) async throws -> Double {
            try checkNoneUnrequested()
            requested += 1
            try Data("\(requested) \(key)\n".utf8).write(to: request, options: .atomic)
            let deadline = CACurrentMediaTime() + seconds
            while arrivals.count < requested {
                guard CACurrentMediaTime() < deadline else {
                    throw Failure("The UI test runner didn't tap \(key) on the software keyboard within \(Int(seconds)) s.")
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            let arrival = arrivals[requested - 1]
            guard arrival.text == key else {
                throw Failure("Tapping \(key) put \(arrival.text.debugDescription) in the input.")
            }
            return arrival.at
        }

        /// A key that arrives unasked would blend into another key's measurement.
        func checkNoneUnrequested() throws {
            guard arrivals.count > requested else { return }
            throw Failure("The input received \(arrivals[requested].text.debugDescription) without a request, "
                          + "after \(requested) requested keys.")
        }

        func stop() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            try? FileManager.default.removeItem(at: request)
        }
    }
    #endif
}
