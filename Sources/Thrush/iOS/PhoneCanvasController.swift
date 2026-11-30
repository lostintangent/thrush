#if os(iOS)
import UIKit

/// UIKit tells view controllers about a turn before it relays the new bounds to their views.
@MainActor final class PhoneCanvasController: UIViewController {
    private let canvas: CanvasView
    private weak var rotation: (any UIViewControllerTransitionCoordinator)?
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
        canvas.terminal.onHeldGridReady = { [weak self] in
            // A frame requested before another turn began must not end the new hold.
            if self?.releaseTask != nil { self?.releaseHold() }
        }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        if !coordinator.targetTransform.isIdentity, canvas.terminal.gridSize != nil {
            releaseTask?.cancel()
            releaseTask = nil
            rotation = coordinator
            canvas.terminal.historyScrollView.endScroll()
            canvas.beginHold()
            let registered = coordinator.animate(alongsideTransition: nil) { [weak self, weak coordinator] _ in
                guard let self, let coordinator, rotation === coordinator else { return }
                finishHold()
            }
            if !registered { finishHold() }
        }
        super.viewWillTransition(to: size, with: coordinator)
    }

    /// Publishes the canvas's grid once the turn has ended, keeping the held frame until the terminal delivers
    /// a frame at that grid, then commits the new layout together with it.
    func finishHold() {
        rotation = nil
        canvas.layoutIfNeeded()
        // Armed before the grid goes out, so a frame that answers at once ends the hold.
        releaseTask = Task { [weak self] in
            do { try await Task.sleep(for: Self.frameWait) } catch { return }
            self?.releaseHold()
        }
        if !canvas.terminal.publishHeldGrid(for: canvas.viewportSize) { releaseHold() }
    }

    /// A connection that is replaying or reconnecting may not answer a resize with a frame, and a
    /// loaded system can take a few hundred milliseconds to draw one.
    static let frameWait = Duration.seconds(1)

    /// Ends any hold now, as when SwiftUI removes the terminal view.
    func releaseHold() {
        releaseTask?.cancel()
        releaseTask = nil
        rotation = nil
        canvas.endHold()
    }
}
#endif
