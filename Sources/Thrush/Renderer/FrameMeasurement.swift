import Metal

/// Timing from the monotonic media clock used by CAMetalDrawable.presentedTime.
package struct FrameMeasurement: Sendable {
    package let generation: UInt64
    package internal(set) var gpuCompleted = false
    package internal(set) var presentedTime: Double?
    package let submittedAt: Double
}

/// Fills in one frame's measurement as its GPU work ends and its drawable presents. `completed` hears as soon as the
/// GPU work ends, and `presented` once both are known.
@MainActor
final class FrameTiming {
    private var frame: FrameMeasurement
    private let completed: ((FrameMeasurement) -> Void)?
    private var presented: ((FrameMeasurement) -> Void)?
    private var gpuKnown = false
    private var presentationKnown = false

    init(_ frame: FrameMeasurement, drawable: MTLDrawable,
         completed: ((FrameMeasurement) -> Void)?, presented: ((FrameMeasurement) -> Void)?) {
        self.frame = frame
        self.completed = completed
        self.presented = presented
        #if targetEnvironment(simulator)
        // The Simulator SDK exposes no drawable presentation handler or timestamp.
        presentationKnown = true
        #else
        if presented != nil {
            drawable.addPresentedHandler { output in
                let time = output.presentedTime
                Task { @MainActor in
                    self.frame.presentedTime = time > 0 ? time : nil
                    self.presentationKnown = true
                    self.resolve()
                }
            }
        }
        #endif
    }

    /// The frame's commands finished, or failed, so the frame never presents.
    func complete(succeeded: Bool) {
        frame.gpuCompleted = succeeded
        gpuKnown = true
        completed?(frame)
        if !succeeded { presentationKnown = true }
        resolve()
    }

    private func resolve() {
        guard gpuKnown, presentationKnown, let presented else { return }
        self.presented = nil
        presented(frame)
    }
}
