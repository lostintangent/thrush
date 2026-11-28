import Foundation
import QuartzCore
import Thrush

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
        /// next key waits until the frame that draws the echo has completed.
        @MainActor static func measure(on view: TerminalMetalView, session: TerminalSession, frames: RenderFrameObservations,
                            interval: Double) async throws -> Typing {
            let writes = InputWrites()
            await session.actor.trace(with: writes)
            view.focusInput()
            let probe = try NativeInteractionProbe(view: view)
            // Let the keyboard and layout settle before the first key.
            try await Task.sleep(for: .milliseconds(450))
            var keys: [Key] = []
            var typed = ""
            for key in "abcdefghijklmnopqrst".map(String.init) {
                typed += key
                writes.latest = nil
                let submissions = view.submissionCount
                let keyAt = CACurrentMediaTime()
                try probe.commit(key)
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

        /// Waits for the screen to end with every typed key, and returns the generation that shows them.
        @MainActor private static func echo(of typed: String, on view: TerminalMetalView, probe: NativeInteractionProbe,
                                 writes: InputWrites, after keyAt: Double) async throws -> UInt64 {
            while true {
                // A write that began before the key belongs to the previous one.
                if let sentAt = writes.latest, sentAt >= keyAt, let shown = view.snapshot,
                   probe.accessibleText.trimmingCharacters(in: .newlines).hasSuffix(typed) {
                    return shown.generation
                }
                guard CACurrentMediaTime() < keyAt + 10 else {
                    let sent = writes.latest.map { $0 >= keyAt } ?? false
                    throw Failure("Key \(typed.suffix(1)) \(sent ? "never echoed" : "never left the socket") within 10 s. "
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
}
