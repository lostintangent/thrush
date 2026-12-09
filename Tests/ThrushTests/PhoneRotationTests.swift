#if os(iOS)
import Testing
import ThrushCore
@testable import Thrush
import UIKit

private extension CanvasView {
    /// Stands in for a keyboard `height` points tall over the canvas's bottom, by moving the keyboard guide.
    func showKeyboard(height: CGFloat) {
        constraints.first { $0.identifier == "keyboard" }?.isActive = false
        let top = keyboardLayoutGuide.topAnchor.constraint(equalTo: bottomAnchor, constant: -height)
        top.identifier = "keyboard"
        top.isActive = true
        setNeedsLayout()
        window?.layoutIfNeeded()
    }
}

/// UIKit supplies the geometry between the canvas's safe top and its bottom. A keyboard covers its bottom only when
/// a test shows one.
@MainActor private struct RotationHost {
    let portrait = CGSize(width: 402, height: 467)
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 860, height: 640))
    let metalView = TerminalMetalView(frame: .zero)
    let canvas: CanvasView

    init() {
        canvas = CanvasView(metalView: metalView)
        canvas.frame = CGRect(origin: CGPoint(x: 35, y: 48), size: portrait)
        window.addSubview(canvas)
        canvas.layoutIfNeeded()
    }

    func showKeyboard(height: CGFloat) { canvas.showKeyboard(height: height) }

    /// The top of the keyboard guide in the window.
    var keyRowTop: CGFloat {
        canvas.convert(CGPoint(x: 0, y: canvas.keyboardLayoutGuide.layoutFrame.minY), to: window).y
    }

    /// Draws the terminal's next frame, as the display link would, which shows any lift waiting for its rows. The
    /// first frame waits for the renderer, which prepares on the main actor.
    func drawFrame() async throws {
        let drawn = metalView.submissionCount
        try await waitFor("the terminal's next frame") {
            metalView.draw()
            return metalView.submissionCount > drawn
        }
        // The view draws no more while three frames are in flight, so the next check starts with none.
        try await waitFor("the terminal's frames to finish") { metalView.inFlight == 0 }
    }

    /// A shell with history whose cursor waits on the grid's last row.
    func showShell() throws -> Terminal {
        var shell = Terminal(size: try #require(metalView.gridSize))
        _ = shell.write(((1..<80).map { "Line \($0)" } + ["~/thrush % "]).joined(separator: "\r\n").utf8)
        metalView.display(shell)
        return shell
    }
}

/// The keyboard resizes the grid to the rows that fit above it, with the same columns. Until the program answers,
/// the old grid waits where the new one will put it, with the cursor's row just above the keyboard, and the answer
/// moves nothing. Cells convert through the lift, and the terminal and the history scroll view stay where they are.
@MainActor @Test func keyboardResizesTheGridAndTheAnswerMovesNothing() async throws {
    let host = RotationHost()
    let metalView = host.metalView
    let grid = try #require(metalView.gridSize)
    var resized: [Terminal.Size] = []
    metalView.onGridSizeChange = { resized.append($0) }
    var shell = try host.showShell()
    let history = metalView.historyScrollView
    #expect(history.superview === host.canvas)
    let resting = (history.convert(history.bounds, to: host.window), metalView.bounds)

    host.showKeyboard(height: 200)
    let fitted = try #require(metalView.gridSize)
    #expect(resized == [fitted] && fitted.columns == grid.columns && fitted.rows < grid.rows)
    let waiting = metalView.convert(metalView.cursorRect, to: host.window)
    #expect(waiting.maxY <= host.keyRowTop && waiting.maxY > host.keyRowTop - 2 * waiting.height,
            "the cursor ends at \(waiting.maxY) over a key row at \(host.keyRowTop)")
    #expect(metalView.bounds == resting.1 && history.convert(history.bounds, to: host.window) == resting.0)
    let touched = metalView.cell(at: metalView.convert(CGPoint(x: waiting.midX, y: waiting.midY), from: host.window))
    #expect(touched?.row == metalView.viewport.cursor?.row)

    shell.resize(to: fitted)
    metalView.display(shell)
    try await host.drawFrame()
    #expect(metalView.convert(metalView.cursorRect, to: host.window) == waiting)
    #expect(history.convert(history.bounds, to: host.window) == resting.0)
}

/// A scroll across the screen's top moves the terminal with the frame that draws the rows the move belongs to, so
/// the screen never shows the new lift over the old rows or the old lift over the new ones.
@MainActor @Test func liftChangesWithTheFrameThatDrawsItsRows() async throws {
    let host = RotationHost()
    let metalView = host.metalView
    host.showKeyboard(height: 200)
    _ = try host.showShell()
    try await host.drawFrame()
    let lifted = metalView.transform
    #expect(lifted.ty < 0)
    let scale = try #require(metalView.metrics).scale
    var drawn: [(lift: Int, ty: CGFloat)] = []
    metalView.onFrameSubmitted = { _, _, _ in drawn.append((metalView.viewport.lift, metalView.transform.ty)) }
    // At the latest, the frame shows the rows at rest above the screen, so this scroll goes past them.
    metalView.setHistoryOffset(metalView.viewport.offset + 3)
    #expect(metalView.viewport.lift == 0 && metalView.transform == lifted)
    try await host.drawFrame()
    #expect(metalView.transform == .identity && !drawn.isEmpty)
    #expect(drawn.allSatisfy { $0.ty == -CGFloat($0.lift) / scale }, "\(drawn)")
}

/// As find's field takes the keyboard, the keyboard can drop the band above its keys for about 100 ms without an
/// animation. The grid keeps its rows through that, so the program isn't resized twice. A keyboard that stays shorter
/// gives the rows back a moment later, and one that moves with an animation gives them back at once.
@MainActor @Test func findKeepsTheGridWhileTheKeyboardBrieflyShortens() async throws {
    let host = RotationHost()
    let metalView = host.metalView
    _ = try host.showShell()
    metalView.findNavigator.present()
    // UIKit moves the guide, then reports the keyboard's frame on the screen.
    func moveKeyboard(height: CGFloat, duration: Double) {
        host.showKeyboard(height: height)
        let bottom = host.canvas.convert(host.canvas.bounds, to: host.window).maxY
        let frame = CGRect(x: 0, y: bottom - height, width: host.window.bounds.width, height: height)
        NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil, userInfo: [
            UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: host.window.convert(frame, to: host.window.screen.coordinateSpace)),
            UIResponder.keyboardAnimationDurationUserInfoKey: duration,
        ])
        host.canvas.layoutIfNeeded()
    }
    moveKeyboard(height: 260, duration: 0.25)
    let docked = try #require(metalView.gridSize)
    var resized: [Terminal.Size] = []
    metalView.onGridSizeChange = { resized.append($0) }

    moveKeyboard(height: 221, duration: 0)
    moveKeyboard(height: 260, duration: 0)
    #expect(resized.isEmpty)

    moveKeyboard(height: 221, duration: 0)
    #expect(resized.isEmpty)
    try await waitFor("the shorter keyboard to count") {
        host.canvas.layoutIfNeeded()
        return !resized.isEmpty
    }
    #expect(resized.count == 1 && resized[0].rows > docked.rows)
    moveKeyboard(height: 100, duration: 0.25)
    #expect(resized.count == 2 && resized[1].rows > resized[0].rows)
}

/// With the keyboard down, rows run on into the home indicator's strip, while Latest stays inside the safe area.
@MainActor @Test func keyboardDownRowsRunUnderTheHomeIndicator() throws {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 600))
    let root = UIViewController()
    root.additionalSafeAreaInsets.bottom = 34
    window.rootViewController = root
    let metalView = TerminalMetalView(frame: .zero)
    let canvas = CanvasView(metalView: metalView)
    canvas.frame = root.view.bounds
    root.view.addSubview(canvas)
    window.isHidden = false
    window.layoutIfNeeded()
    let safeBottom = canvas.safeAreaLayoutGuide.layoutFrame.maxY
    #expect(safeBottom <= canvas.bounds.maxY - 34 && metalView.viewport.inset == 0)
    let frame = metalView.convert(metalView.bounds, to: canvas)
    #expect(frame.maxY == canvas.bounds.maxY)
    let metrics = try #require(metalView.metrics)
    let size = try #require(metalView.gridSize)
    let safe = metrics.size(in: CGSize(width: frame.width, height: safeBottom - frame.minY))
    #expect(size == metrics.size(in: metalView.bounds.size) && size.rows > safe.rows)
    #expect(metalView.convert(metalView.cellRect(row: size.rows - 1, column: 0), to: canvas).maxY > safeBottom)

    var shell = Terminal(size: size)
    _ = shell.write((1...80).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    metalView.display(shell)
    metalView.setHistoryOffset(4)
    window.layoutIfNeeded()
    func buttons(in view: UIView) -> [UIButton] { view.subviews.flatMap { ($0 as? UIButton).map { [$0] } ?? buttons(in: $0) } }
    let latest = try #require(buttons(in: canvas).first { $0.accessibilityIdentifier == "terminal.latest" })
    #expect(!latest.isHidden && abs(latest.convert(latest.bounds, to: canvas).maxY - (safeBottom - 8)) < 0.5)

    // At the latest row the scroll indicator rests at the end of its track, still above the home indicator.
    metalView.setHistoryOffset(0)
    let scroll = try #require(latest.superview?.subviews.first { $0 is UIScrollView } as? UIScrollView)
    scroll.flashScrollIndicators()
    scroll.layoutIfNeeded()
    let indicator = try #require(scroll.subviews.first { "\(type(of: $0))".contains("ScrollIndicator") && $0.frame.height > $0.frame.width })
    #expect(indicator.convert(indicator.bounds, to: canvas).maxY <= safeBottom)
}

/// Stands in for UIKit's coordinator, so a test runs the turn's animation and its end when it chooses.
@MainActor private final class TurnCoordinator: NSObject, UIViewControllerTransitionCoordinator {
    let targetTransform: CGAffineTransform
    private var animations: [(any UIViewControllerTransitionCoordinatorContext) -> Void] = []
    private var completions: [(any UIViewControllerTransitionCoordinatorContext) -> Void] = []

    init(targetTransform: CGAffineTransform) { self.targetTransform = targetTransform }

    func runAnimation() { animations.forEach { $0(self) } }
    func runCompletion() { completions.forEach { $0(self) } }

    var isAnimated: Bool { true }
    var transitionDuration: TimeInterval { 0.3 }
    var presentationStyle: UIModalPresentationStyle { .none }
    var initiallyInteractive: Bool { false }
    var isInterruptible: Bool { false }
    var isInteractive: Bool { false }
    var isCancelled: Bool { false }
    var percentComplete: CGFloat { 0 }
    var completionVelocity: CGFloat { 1 }
    var completionCurve: UIView.AnimationCurve { .easeInOut }
    var containerView: UIView { UIView() }
    func viewController(forKey key: UITransitionContextViewControllerKey) -> UIViewController? { nil }
    func view(forKey key: UITransitionContextViewKey) -> UIView? { nil }

    func animate(alongsideTransition animation: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?,
                 completion: ((any UIViewControllerTransitionCoordinatorContext) -> Void)? = nil) -> Bool {
        if let animation { animations.append(animation) }
        if let completion { completions.append(completion) }
        return true
    }

    func animateAlongsideTransition(in view: UIView?,
                                    animation: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?,
                                    completion: ((any UIViewControllerTransitionCoordinatorContext) -> Void)? = nil) -> Bool {
        animate(alongsideTransition: animation, completion: completion)
    }

    func notifyWhenInteractionEnds(_ handler: @escaping (any UIViewControllerTransitionCoordinatorContext) -> Void) {}
    func notifyWhenInteractionChanges(_ handler: @escaping (any UIViewControllerTransitionCoordinatorContext) -> Void) {}
}

/// A window whose root is the canvas's controller, as SwiftUI mounts it, so UIKit's turn reaches the controller.
@MainActor private struct TurningWindow {
    let window: UIWindow
    let metalView = TerminalMetalView(frame: .zero)
    let canvas: CanvasView
    let controller: PhoneCanvasController

    init(size: CGSize) {
        window = UIWindow(frame: CGRect(origin: .zero, size: size))
        canvas = CanvasView(metalView: metalView)
        controller = PhoneCanvasController(canvas)
        window.rootViewController = controller
        window.isHidden = false
        window.layoutIfNeeded()
    }

    /// Begins a turn to `size` and lays out the destination, as UIKit does before the turn's animation.
    func beginTurn(to size: CGSize, transform: CGAffineTransform) -> TurnCoordinator {
        let coordinator = TurnCoordinator(targetTransform: transform)
        controller.viewWillTransition(to: size, with: coordinator)
        window.frame.size = size
        controller.view.frame.size = size
        window.layoutIfNeeded()
        return coordinator
    }
}

/// Rotating, unfolding and folding each publish the destination grid in the turn's animation, so the program
/// answers while the turn moves. Its frames wait, the latest taking the place of earlier ones, and the latest
/// commits with the new bounds when the turn ends, with no second resize.
@MainActor @Test func turnPublishesItsGridWhileItMovesAndCommitsTheLatestFrameWhenItEnds() throws {
    let turns: [(from: CGSize, to: CGSize, transform: CGAffineTransform)] = [
        (CGSize(width: 466, height: 678), CGSize(width: 678, height: 466), CGAffineTransform(rotationAngle: .pi / 2)),
        (CGSize(width: 466, height: 678), CGSize(width: 669, height: 951), .identity),
        (CGSize(width: 669, height: 951), CGSize(width: 466, height: 678), .identity),
    ]
    for turn in turns {
        let host = TurningWindow(size: turn.from)
        let metalView = host.metalView
        let startGrid = try #require(metalView.gridSize)
        var shell = Terminal(size: startGrid)
        _ = shell.write("before the turn\r\n".utf8)
        metalView.display(shell)
        let held = try #require(metalView.viewport.source)
        let heldDrawable = metalView.metalLayer.drawableSize
        var published: [Terminal.Size] = []
        metalView.onGridSizeChange = { published.append($0) }

        let coordinator = host.beginTurn(to: turn.to, transform: turn.transform)
        #expect(metalView.holdsGridGeometry && published.isEmpty)
        coordinator.runAnimation()
        let grid = try #require(published.first)
        #expect(published == [grid] && grid != startGrid)

        shell.resize(to: grid)
        metalView.display(shell)
        _ = shell.write("\u{1b}[Hredrawn".utf8)
        metalView.display(shell)
        #expect(metalView.holdsGridGeometry)
        #expect(metalView.viewport.source?.generation == held.generation)
        // A taller canvas draws rows around the held grid, so the drawable grows by them and stays centered on it.
        let around = metalView.viewport.rowsAround
        let rowHeight = try #require(metalView.metrics).rowHeightPixels
        #expect((around > 0) == (turn.to.height > turn.from.height))
        #expect(metalView.contentMode == (around > 0 ? .left : .topLeft))
        #expect(metalView.metalLayer.drawableSize == CGSize(width: heldDrawable.width,
                                                 height: heldDrawable.height + CGFloat(2 * around * rowHeight)))

        coordinator.runCompletion()
        #expect(!metalView.holdsGridGeometry)
        #expect(metalView.contentMode == .topLeft)
        #expect(metalView.bounds.size == host.canvas.viewportSize)
        #expect(metalView.viewport.source?.generation == shell.generation)
        #expect(published == [grid])
    }
}

#endif
