#if os(iOS)
import UIKit

/// UIKit tells view controllers about a turn before it relays the new bounds to their views.
@MainActor final class PhoneCanvasController: UIViewController {
    private let canvas: CanvasView
    private weak var turn: (any UIViewControllerTransitionCoordinator)?
    private var releaseTask: Task<Void, Never>?

    init(_ canvas: CanvasView) {
        self.canvas = canvas
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() { view = canvas }

    /// SwiftUI asks this controller for the status bar's style, rather than reading the view's status bar
    /// scheme, while the canvas starts inside the safe area, as it does below a host's header or where the
    /// status bar sits beside the camera. Away from the status bar, the host's own style stands.
    override var preferredStatusBarStyle: UIStatusBarStyle {
        guard let scheme = canvas.statusBarScheme else { return parent?.preferredStatusBarStyle ?? .default }
        return scheme == .dark ? .lightContent : .darkContent
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        canvas.metalView.onHeldGridReady = { [weak self] in
            // A frame that arrives while the turn moves waits for its end, where finishHold finds it.
            if self?.releaseTask != nil { self?.releaseHold() }
        }
    }

    /// Rotating turns the canvas, and folding or unfolding a phone resizes it in a turn that doesn't rotate.
    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        if !coordinator.targetTransform.isIdentity || size != view.bounds.size, canvas.metalView.gridSize != nil {
            releaseTask?.cancel()
            releaseTask = nil
            turn = coordinator
            canvas.metalView.historyScrollView.endScroll()
            canvas.beginHold()
            // The keyboard lays out again for the new size after the turn, so with it up the grid waits for the end.
            let keyboardDown = canvas.metalView.viewport.inset == 0
            let registered = coordinator.animate { [weak self, weak coordinator] _ in
                // UIKit has laid out the destination, so the program answers while the turn moves.
                guard let self, let coordinator, turn === coordinator, keyboardDown else { return }
                canvas.layoutIfNeeded()
                canvas.layoutViewport()
                _ = canvas.metalView.publishHeldGrid(for: canvas.viewportSize)
            } completion: { [weak self, weak coordinator] _ in
                guard let self, let coordinator, turn === coordinator else { return }
                finishHold()
            }
            if !registered { finishHold() }
        }
        super.viewWillTransition(to: size, with: coordinator)
    }

    /// Commits the frame that waited for the turn's end with the new layout. Without one, it keeps the held
    /// frame until the terminal delivers a frame at the canvas's grid, publishing that grid if the turn didn't.
    func finishHold() {
        turn = nil
        canvas.layoutIfNeeded()
        canvas.layoutViewport()
        // Armed before the grid goes out, so a frame that answers at once ends the hold.
        releaseTask?.cancel()
        releaseTask = Task { [weak self] in
            do { try await Task.sleep(for: Self.frameWait) } catch { return }
            self?.releaseHold()
        }
        if !canvas.metalView.publishHeldGrid(for: canvas.viewportSize) { releaseHold() }
    }

    /// A connection that is replaying or reconnecting may not answer a resize with a frame, and a
    /// loaded system can take a few hundred milliseconds to draw one.
    static let frameWait = Duration.seconds(1)

    /// Ends any hold now, as when SwiftUI removes the terminal view.
    func releaseHold() {
        releaseTask?.cancel()
        releaseTask = nil
        turn = nil
        canvas.endHold()
    }
}
#endif
