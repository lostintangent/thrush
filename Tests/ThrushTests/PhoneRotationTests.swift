#if os(iOS)
import Metal
import Testing
import ThrushCore
@testable import Thrush
import UIKit

/// UIKit supplies the geometry between the canvas's safe top and its bottom. A keyboard covers its bottom only when
/// a test shows one.
@MainActor private struct RotationHost {
    let portrait = CGSize(width: 402, height: 467)
    let landscape = CGSize(width: 750, height: 178)
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 860, height: 640))
    let terminal = TerminalMetalView(frame: .zero)
    let canvas: CanvasView

    init() {
        canvas = CanvasView(terminal: terminal)
        canvas.frame = CGRect(origin: CGPoint(x: 35, y: 48), size: portrait)
        window.addSubview(canvas)
        canvas.layoutIfNeeded()
    }

    func resize(to size: CGSize) {
        canvas.frame.size = size
        canvas.setNeedsLayout()
        window.layoutIfNeeded()
        canvas.layoutIfNeeded()
    }

    var usableRect: CGRect {
        var rect = canvas.safeAreaLayoutGuide.layoutFrame
        rect.size.height = max(0, min(canvas.bounds.maxY, canvas.keyboardLayoutGuide.layoutFrame.minY) - rect.minY)
        return canvas.convert(rect, to: window)
    }

    func cellInWindow(row: Int, column: Int = 0) -> CGRect {
        terminal.convert(terminal.cellRect(row: row, column: column), to: window)
    }

    /// Stands in for a keyboard `height` points tall over the canvas's bottom, by moving the keyboard guide.
    func showKeyboard(height: CGFloat) {
        canvas.constraints.first { $0.identifier == "keyboard" }?.isActive = false
        let top = canvas.keyboardLayoutGuide.topAnchor.constraint(equalTo: canvas.bottomAnchor, constant: -height)
        top.identifier = "keyboard"
        top.isActive = true
        canvas.setNeedsLayout()
        window.layoutIfNeeded()
    }

    /// The top of the keyboard guide in the window.
    var keyRowTop: CGFloat {
        canvas.convert(CGPoint(x: 0, y: canvas.keyboardLayoutGuide.layoutFrame.minY), to: window).y
    }

    /// Draws the terminal's next frame, as the display link would, which shows any lift waiting for its rows. The
    /// first frame waits for the renderer, which prepares on the main actor.
    func drawFrame() async throws {
        let drawn = terminal.submissionCount
        let deadline = ContinuousClock.now + .seconds(5)
        while terminal.submissionCount == drawn, ContinuousClock.now < deadline {
            terminal.draw(in: terminal)
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(terminal.submissionCount > drawn, "The terminal drew no frame")
    }

    /// A shell with history whose cursor waits on the grid's last row.
    func showShell() throws -> Terminal {
        var shell = Terminal(size: try #require(terminal.gridSize))
        _ = shell.write(((1..<80).map { "Line \($0)" } + ["~/thrush % "]).joined(separator: "\r\n").utf8)
        terminal.display(shell)
        return shell
    }
}

/// The keyboard resizes the grid to the rows that fit above it, with the same columns. Until the program answers,
/// the old grid waits where the new one will put it, with the cursor's row just above the keyboard, and the answer
/// moves nothing. Cells convert through the lift, and the terminal and the history scroll view stay where they are.
@MainActor @Test func keyboardResizesTheGridAndTheAnswerMovesNothing() async throws {
    let host = RotationHost()
    let terminal = host.terminal
    let grid = try #require(terminal.gridSize)
    var resized: [Terminal.Size] = []
    terminal.onGridSizeChange = { resized.append($0) }
    var shell = try host.showShell()
    let history = terminal.historyScrollView
    #expect(history.superview === host.canvas)
    let resting = (history.convert(history.bounds, to: host.window), terminal.bounds)

    host.showKeyboard(height: 200)
    let fitted = try #require(terminal.gridSize)
    #expect(resized == [fitted] && fitted.columns == grid.columns && fitted.rows < grid.rows)
    let waiting = terminal.convert(terminal.cursorRect, to: host.window)
    #expect(waiting.maxY <= host.keyRowTop && waiting.maxY > host.keyRowTop - 2 * waiting.height,
            "the cursor ends at \(waiting.maxY) over a key row at \(host.keyRowTop)")
    #expect(terminal.bounds == resting.1 && history.convert(history.bounds, to: host.window) == resting.0)
    let touched = terminal.cell(at: terminal.convert(CGPoint(x: waiting.midX, y: waiting.midY), from: host.window))
    #expect(touched?.row == terminal.snapshot?.cursorRow)

    shell.resize(to: fitted)
    terminal.display(shell)
    try await host.drawFrame()
    #expect(terminal.convert(terminal.cursorRect, to: host.window) == waiting)
    #expect(terminal.viewport.isAtLatest && history.convert(history.bounds, to: host.window) == resting.0)
}

/// A scroll across the screen's top moves the terminal with the frame that draws the rows the move belongs to, so
/// the screen never shows the new lift over the old rows or the old lift over the new ones.
@MainActor @Test func liftChangesWithTheFrameThatDrawsItsRows() async throws {
    let host = RotationHost()
    let terminal = host.terminal
    host.showKeyboard(height: 200)
    _ = try host.showShell()
    try await host.drawFrame()
    let lifted = terminal.transform
    #expect(lifted.ty < 0)
    let scale = try #require(terminal.metrics).scale
    var drawn: [(lift: Int, ty: CGFloat)] = []
    terminal.onFrameSubmitted = { _, _, _ in drawn.append((terminal.viewport.lift, terminal.transform.ty)) }
    // At the latest, the drawing shows the rows at rest above the screen, so this scroll goes past them.
    terminal.setHistoryOffset(terminal.viewport.offset + 3)
    #expect(terminal.viewport.lift == 0 && terminal.transform == lifted)
    try await host.drawFrame()
    #expect(terminal.transform == .identity && !drawn.isEmpty)
    #expect(drawn.allSatisfy { $0.ty == -CGFloat($0.lift) / scale }, "\(drawn)")
}

/// Output can leave a lift waiting for the frame that draws its rows just as the keyboard moves. The keyboard's move
/// still carries the terminal inside its animation, and the waiting lift by as much, so the screen rides the
/// keyboard's curve and the frame lands where the keyboard leaves it.
@MainActor @Test func keyboardMovesTheTerminalWhileALiftWaitsForItsRows() async throws {
    let host = RotationHost()
    host.window.isHidden = false
    defer { host.window.isHidden = true }
    let terminal = host.terminal
    host.showKeyboard(height: 200)
    let grid = try #require(terminal.gridSize)
    var shell = Terminal(size: grid)
    // Three rows of history, fewer than fit under the keyboard, so each new one raises the rows at rest.
    _ = shell.write(((1...grid.rows + 2).map { "Line \($0)" } + ["~/thrush % "]).joined(separator: "\r\n").utf8)
    terminal.display(shell)
    try await host.drawFrame()
    let scale = try #require(terminal.metrics).scale
    func lift() -> CGFloat { -CGFloat(terminal.viewport.lift) / scale }
    _ = shell.write("\r\n~/thrush % ".utf8)
    terminal.display(shell)
    let (shown, waiting) = (terminal.transform.ty, lift())
    try #require(shown != waiting, "The output's lift doesn't wait for its frame")

    UIView.animate(withDuration: 5) { host.showKeyboard(height: 0) }
    #expect(terminal.layer.animationKeys()?.contains("transform") == true)
    #expect(terminal.transform.ty == shown + lift() - waiting)
    try await host.drawFrame()
    #expect(terminal.transform.ty == lift())
}

/// With the keyboard up, the lift raises the rows at rest past the canvas's top. Their links aren't on the canvas, so
/// the rotor leaves them out, and a drag above the canvas reaches only the first row it shows.
@MainActor @Test func rowsTheLiftRaisesPastTheCanvasHaveNoLinksOrCells() throws {
    let host = RotationHost()
    let terminal = host.terminal
    host.showKeyboard(height: 200)
    var shell = Terminal(size: try #require(terminal.gridSize))
    let named = "\u{1b}]8;;https://example.com/named\u{1b}\\named\u{1b}]8;;\u{1b}\\"
    _ = shell.write(((1..<80).map { "\($0) https://example.com/\($0) \(named)" } + ["~/thrush % "])
        .joined(separator: "\r\n").utf8)
    terminal.display(shell)
    let first = terminal.viewport.firstRowOnCanvas
    try #require(first > 0, "The lift raises no rows past the canvas's top")

    let rows = terminal.visibleLinks().flatMap(\.runs).map(\.row)
    #expect(rows.min() == first, "Links on rows \(Set(rows).sorted())")
    let above = terminal.convert(CGPoint(x: 20, y: -20), from: host.canvas)
    #expect(terminal.cell(at: above)?.row == first)
}

/// A frame that presents in the transaction waits for the frame before it, which presents straight from the GPU,
/// so that earlier frame can't reach the screen after it. Opening Vim with the keyboard up draws the command line
/// with the shell's lift and then Vim's page without it, and Vim's page must be what stays on screen.
@MainActor @Test func presentingTheOtherWayWaitsForTheFrameBefore() async throws {
    let host = RotationHost()
    let terminal = host.terminal
    host.showKeyboard(height: 200)
    var shell = try host.showShell()
    try await host.drawFrame()
    _ = shell.write("vim".utf8)
    terminal.display(shell)
    try await host.drawFrame()
    #expect(!terminal.presentsWithTransaction && terminal.transform.ty < 0)

    // The GPU holds the next frame until the gate opens, as a slow one would.
    let queue = try #require(terminal.lastFrameCommands).commandQueue
    let gate = try #require(queue.device.makeSharedEvent())
    defer { gate.signaledValue = 1 }
    let held = try #require(queue.makeCommandBuffer())
    held.encodeWaitForEvent(gate, value: 1)
    held.commit()
    let drawn = terminal.submissionCount
    _ = shell.write(" note.txt".utf8)
    terminal.display(shell)
    terminal.draw(in: terminal)
    let earlier = try #require(terminal.lastFrameCommands)
    try #require(terminal.submissionCount == drawn + 1 && !terminal.presentsWithTransaction)
    var earlierStatus: MTLCommandBufferStatus?
    terminal.onFrameSubmitted = { _, _, _ in earlierStatus = earlier.status }
    _ = shell.write("\r\n\u{1b}[?1049h\u{1b}[H\u{1b}[2J~".utf8)
    terminal.display(shell)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { gate.signaledValue = 1 }
    terminal.draw(in: terminal)
    #expect(terminal.submissionCount == drawn + 2 && terminal.presentsWithTransaction && terminal.transform == .identity)
    #expect(earlierStatus == .completed, "The frame before was \(earlierStatus.map { "\($0.rawValue)" } ?? "not drawn")")
}

/// A turn with the keyboard up keeps the cursor just above the key row while the old grid is held, and leaves it
/// there when the program answers with the new one.
@MainActor @Test func turningWithTheKeyboardUpKeepsTheCursorAboveTheKeyRow() async throws {
    let portrait = (size: CGSize(width: 402, height: 700), keyboard: CGFloat(300))
    let landscape = (size: CGSize(width: 750, height: 400), keyboard: CGFloat(180))
    for (from, to) in [(landscape, portrait), (portrait, landscape)] {
        let host = RotationHost()
        let terminal = host.terminal
        host.resize(to: from.size)
        host.showKeyboard(height: from.keyboard)
        var shell = try host.showShell()
        try await host.drawFrame()
        func cursor() -> CGRect { terminal.convert(terminal.cursorRect, to: host.window) }
        func expectAboveTheKeyRow(_ cursor: CGRect, _ moment: String) {
            #expect(cursor.maxY <= host.keyRowTop && cursor.maxY > host.keyRowTop - 2 * cursor.height,
                    "\(moment), the cursor ends at \(cursor.maxY) over a key row at \(host.keyRowTop)")
        }
        expectAboveTheKeyRow(cursor(), "Before the turn")

        host.canvas.beginHold()
        host.resize(to: to.size)
        host.showKeyboard(height: to.keyboard)
        let held = cursor()
        expectAboveTheKeyRow(held, "While the grid is held")

        host.canvas.endHold()
        host.canvas.layoutIfNeeded()
        shell.resize(to: try #require(terminal.gridSize))
        terminal.display(shell)
        try await host.drawFrame()
        #expect(abs(cursor().maxY - held.maxY) < 0.5, "The cursor moved from \(held.maxY) to \(cursor().maxY)")
        expectAboveTheKeyRow(cursor(), "After the answer")
    }
}

/// Selection handles clip at the canvas's padding like the rows they mark, so a row the lift took above it shows none.
/// They move with the frame that moves the rows, so a scroll that brings the row back shows them on it.
@MainActor @Test func selectionHandlesClipWithTheirRows() async throws {
    let host = RotationHost()
    let terminal = host.terminal
    host.showKeyboard(height: 200)
    _ = try host.showShell()
    try await host.drawFrame()
    let history = terminal.historyScrollView
    history.selectAccessibleLine(0)
    let targets = history.subviews.filter { $0.subviews.contains { $0 is any UITextSelectionHandleView } }
    #expect(targets.count == 2 && targets.allSatisfy(\.isHidden))
    history.selectAccessibleLine(try #require(terminal.snapshot).cursorRow)
    #expect(targets.allSatisfy { !$0.isHidden })

    history.selectAccessibleLine(0)
    // Past the rows at rest, the scroll brings new rows and the selected one with them.
    terminal.setHistoryOffset(terminal.viewport.offset + 3)
    // The run loop lays the scroll out before the display link draws the frame.
    host.window.layoutIfNeeded()
    try await host.drawFrame()
    let shown = targets.map(\.frame)
    #expect(targets.allSatisfy { !$0.isHidden })
    history.synchronize()
    #expect(targets.map(\.frame) == shown)
}

/// With the keyboard down, rows run on into the home indicator's strip, while Latest stays inside the safe area.
@MainActor @Test func keyboardDownRowsRunUnderTheHomeIndicator() throws {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 600))
    let root = UIViewController()
    root.additionalSafeAreaInsets.bottom = 34
    window.rootViewController = root
    let terminal = TerminalMetalView(frame: .zero)
    let canvas = CanvasView(terminal: terminal)
    canvas.frame = root.view.bounds
    root.view.addSubview(canvas)
    window.isHidden = false
    window.layoutIfNeeded()
    let safeBottom = canvas.safeAreaLayoutGuide.layoutFrame.maxY
    #expect(safeBottom <= canvas.bounds.maxY - 34 && terminal.viewport.inset == 0)
    let frame = terminal.convert(terminal.bounds, to: canvas)
    #expect(frame.maxY == canvas.bounds.maxY)
    let metrics = try #require(terminal.metrics)
    let size = try #require(terminal.gridSize)
    let safe = metrics.size(in: CGSize(width: frame.width, height: safeBottom - frame.minY))
    #expect(size == metrics.size(in: terminal.bounds.size) && size.rows > safe.rows)
    #expect(terminal.convert(terminal.cellRect(row: size.rows - 1, column: 0), to: canvas).maxY > safeBottom)

    var shell = Terminal(size: size)
    _ = shell.write((1...80).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    terminal.display(shell)
    terminal.setHistoryOffset(4)
    window.layoutIfNeeded()
    func buttons(in view: UIView) -> [UIButton] { view.subviews.flatMap { ($0 as? UIButton).map { [$0] } ?? buttons(in: $0) } }
    let latest = try #require(buttons(in: canvas).first { $0.accessibilityIdentifier == "terminal.latest" })
    #expect(!latest.isHidden && abs(latest.convert(latest.bounds, to: canvas).maxY - (safeBottom - 8)) < 0.5)

    // At the latest row the scroll indicator rests at the end of its track, still above the home indicator.
    terminal.setHistoryOffset(0)
    let scroll = try #require(latest.superview?.subviews.first { $0 is UIScrollView } as? UIScrollView)
    scroll.flashScrollIndicators()
    scroll.layoutIfNeeded()
    let indicator = try #require(scroll.subviews.first { "\(type(of: $0))".contains("ScrollIndicator") && $0.frame.height > $0.frame.width })
    #expect(indicator.convert(indicator.bounds, to: canvas).maxY <= safeBottom)
}

/// A shorter canvas lifts the held grid, so the cursor stays in view while the turn holds the old grid.
@MainActor @Test func rotatingLiveCanvasKeepsTheHeldCursorInView() throws {
    let host = RotationHost()
    let terminal = host.terminal
    let portraitGrid = try #require(terminal.gridSize)
    var shell = Terminal(size: portraitGrid)
    let output = (1..<(portraitGrid.rows - 1)).map { "Compile unit \($0)" } + ["Build complete.", "~/thrush % "]
    _ = shell.write(output.joined(separator: "\r\n").utf8)
    terminal.display(shell)
    let cursor = try #require(terminal.snapshot).cursorRow
    #expect(cursor == portraitGrid.rows - 1)
    let sourceCursor = terminal.cursorRect
    let sourceDrawable = terminal.drawableSize
    let portraitViewport = host.usableRect
    #expect(host.canvas.viewportSize == portraitViewport.size)
    #expect(host.usableRect.contains(terminal.convert(sourceCursor, to: host.window)))
    #expect(sourceCursor.maxY > host.landscape.height)

    host.canvas.beginHold()
    host.resize(to: host.landscape)
    #expect(host.canvas.viewportSize == host.usableRect.size)
    #expect(host.usableRect.height < portraitViewport.height)
    #expect(terminal.gridSize == portraitGrid)
    #expect(terminal.drawableSize == sourceDrawable)
    #expect(terminal.cursorRect == sourceCursor)
    #expect(terminal.viewport.isAtLatest)
    let heldCursor = terminal.convert(terminal.cursorRect, to: host.window)
    #expect(host.usableRect.contains(heldCursor))
    #expect(host.usableRect.contains(host.cellInWindow(row: cursor - 1)))

    host.canvas.endHold()
    host.canvas.layoutIfNeeded()
    let settled = try #require(terminal.gridSize)
    #expect(settled.rows < portraitGrid.rows && settled.columns > portraitGrid.columns)
    #expect(terminal.bounds.size == host.canvas.viewportSize)
    host.resize(to: host.portrait)
    #expect(terminal.gridSize == portraitGrid)
}

/// History archived on replacement stays above the live screen even as the canvas grows.
@MainActor @Test func growingReplacementShellKeepsItsPromptBelowItsOwnHistory() async throws {
    let host = RotationHost()
    let terminal = host.terminal
    host.resize(to: host.landscape)
    let size = try #require(terminal.gridSize)
    var shell = Terminal(size: size)
    _ = shell.write(String(repeating: "archived\r\n", count: 60).utf8)
    shell.startNewShell(at: size)
    let rows = Array(repeating: "fresh", count: size.rows + 2) + ["new$ "]
    _ = shell.write(rows.joined(separator: "\r\n").utf8)
    terminal.replaceDisplayedSnapshot(shell.snapshot(), receivedAt: nil, archivingMainScreen: true)
    #expect(shell.snapshot().currentShellHistoryCount == 3)
    #expect(terminal.historyCount > shell.snapshot().currentShellHistoryCount)

    host.canvas.beginHold()
    host.resize(to: host.portrait)
    // The wait brings history into the drawing, and its lift moves with the frame that draws it.
    try await host.drawFrame()
    let held = terminal.convert(terminal.cursorRect, to: host.window)
    #expect(terminal.publishHeldGrid(for: host.canvas.viewportSize))
    let destination = try #require(terminal.gridSize)
    terminal.onHeldGridReady = { host.canvas.endHold() }
    shell.resize(to: destination)
    terminal.replaceDisplayedSnapshot(shell.snapshot(), receivedAt: nil)
    #expect(!terminal.holdsGridGeometry)
    try await host.drawFrame()
    #expect(terminal.convert(terminal.cursorRect, to: host.window) == held)
    let displayed = try #require(terminal.snapshot)
    #expect(displayed.rows[displayed.cursorRow].text == "new$ ")
    #expect(displayed.history.contains { $0.text == "archived" })
}

/// A taller grid pulls history back above a cursor on the bottom row, so the held source
/// frame waits where the resized frame will draw the prompt.
@MainActor @Test func growingTurnHoldsThePromptWhereTheTallerGridPullsIt() throws {
    // A little history all comes back, and plenty of it fills the taller grid.
    for lines in [19, 60] {
        let host = RotationHost()
        let terminal = host.terminal
        host.resize(to: host.landscape)
        let landscapeGrid = try #require(terminal.gridSize)
        var shell = Terminal(size: landscapeGrid)
        _ = shell.write(((1..<lines).map { "Line \($0)" } + ["~/thrush % "]).joined(separator: "\r\n").utf8)
        terminal.display(shell)
        #expect(terminal.snapshot?.cursorRow == landscapeGrid.rows - 1)

        host.canvas.beginHold()
        host.resize(to: host.portrait)
        let held = terminal.convert(terminal.cursorRect, to: host.window)
        #expect(host.usableRect.contains(held))

        host.canvas.endHold()
        host.canvas.layoutIfNeeded()
        shell.resize(to: try #require(terminal.gridSize))
        terminal.display(shell)
        let settled = terminal.convert(terminal.cursorRect, to: host.window)
        #expect(terminal.snapshot?.rows[terminal.snapshot!.cursorRow].text.hasPrefix("~/thrush %") == true)
        #expect(settled == held, "\(lines) lines held the prompt at \(held.minY), settled at \(settled.minY)")
    }
}

@MainActor @Test func rotatingScrolledCanvasKeepsTheFirstVisibleHistoryRowsInPlace() throws {
    let host = RotationHost()
    let terminal = host.terminal
    let portraitGrid = try #require(terminal.gridSize)
    var shell = Terminal(size: portraitGrid)
    _ = shell.write((1...(portraitGrid.rows + 8)).map { "Log entry \($0)" }.joined(separator: "\r\n").utf8)
    terminal.display(shell)
    terminal.setHistoryOffset(5)
    let visibleRows = try #require(terminal.snapshot).rows.prefix(3).map(\.text)
    #expect(visibleRows == ["Log entry 4", "Log entry 5", "Log entry 6"])
    let firstCell = host.cellInWindow(row: 0)
    #expect(!firstCell.isEmpty)

    host.canvas.beginHold()
    host.resize(to: host.landscape)
    #expect(host.canvas.viewportSize == host.usableRect.size)
    #expect(terminal.gridSize == portraitGrid)
    #expect(terminal.viewport.offset == 5)
    #expect(terminal.snapshot?.rows.prefix(3).map(\.text) == visibleRows)
    #expect(host.cellInWindow(row: 0) == firstCell)
    #expect(host.usableRect.contains(firstCell))
    #expect(host.usableRect.contains(host.cellInWindow(row: 2)))

    host.canvas.endHold()
    host.canvas.layoutIfNeeded()
    #expect(terminal.bounds.size == host.usableRect.size)
}

/// Drawing the source grid in the destination bounds would show its top rows for a frame.
/// The canvas keeps the held frame until the terminal delivers the destination grid.
@MainActor @Test func heldCanvasMovesToTheDestinationWithItsFirstResizedFrame() async throws {
    let host = RotationHost()
    let terminal = host.terminal
    let portraitGrid = try #require(terminal.gridSize)
    var shell = Terminal(size: portraitGrid)
    let output = (1..<(portraitGrid.rows - 1)).map { "Compile unit \($0)" } + ["Build complete.", "~/thrush % "]
    _ = shell.write(output.joined(separator: "\r\n").utf8)
    terminal.display(shell)
    var emitted: [Terminal.Size] = []
    terminal.onGridSizeChange = { emitted.append($0) }
    var ready = 0
    terminal.onHeldGridReady = {
        ready += 1
        host.canvas.endHold()
    }

    host.canvas.beginHold()
    host.resize(to: host.landscape)
    let heldBounds = terminal.bounds
    let heldCursor = terminal.convert(terminal.cursorRect, to: host.window)
    #expect(terminal.publishHeldGrid(for: host.canvas.viewportSize))
    let settled = try #require(emitted.first)
    #expect(emitted == [settled] && terminal.gridSize == settled)
    #expect(settled.rows < portraitGrid.rows && settled.columns > portraitGrid.columns)
    host.canvas.layoutIfNeeded()
    #expect(terminal.holdsGridGeometry && terminal.bounds == heldBounds)
    #expect(terminal.convert(terminal.cursorRect, to: host.window) == heldCursor)

    _ = shell.write("l".utf8)
    terminal.display(shell)
    #expect(ready == 0 && terminal.holdsGridGeometry && terminal.bounds == heldBounds)

    shell.resize(to: settled)
    terminal.display(shell)
    #expect(ready == 1 && !terminal.holdsGridGeometry)
    #expect(terminal.bounds.size == host.canvas.viewportSize)
    #expect(emitted == [settled])
    try await host.drawFrame()
    let cursor = terminal.convert(terminal.cursorRect, to: host.window)
    #expect(host.usableRect.contains(cursor))
    #expect(abs(cursor.maxY - heldCursor.maxY) < cursor.height)
}

@MainActor @Test func heldCanvasReleasesWhenTheConnectionSendsNoResizedFrame() async throws {
    let host = RotationHost()
    let controller = PhoneCanvasController(host.canvas)
    controller.loadViewIfNeeded()
    let terminal = host.terminal
    terminal.display(Terminal(size: try #require(terminal.gridSize)))
    host.canvas.beginHold()
    host.resize(to: host.landscape)
    controller.finishHold()
    #expect(terminal.holdsGridGeometry)
    try await Task.sleep(for: PhoneCanvasController.frameWait * 2)
    #expect(!terminal.holdsGridGeometry)
    #expect(terminal.bounds.size == host.canvas.viewportSize)
}

/// The release is armed before the grid goes out, so a frame that answers at once ends the hold.
@MainActor @Test func heldCanvasReleasesOnAFrameThatAnswersAtOnce() throws {
    let host = RotationHost()
    let controller = PhoneCanvasController(host.canvas)
    controller.loadViewIfNeeded()
    let terminal = host.terminal
    var shell = Terminal(size: try #require(terminal.gridSize))
    terminal.display(shell)
    terminal.onGridSizeChange = { size in
        shell.resize(to: size)
        terminal.display(shell)
    }
    host.canvas.beginHold()
    host.resize(to: host.landscape)
    controller.finishHold()
    #expect(!terminal.holdsGridGeometry)
    #expect(terminal.bounds.size == host.canvas.viewportSize)
    #expect(terminal.snapshot?.size == terminal.gridSize)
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
    let terminal = TerminalMetalView(frame: .zero)
    let canvas: CanvasView
    let controller: PhoneCanvasController

    init(size: CGSize) {
        window = UIWindow(frame: CGRect(origin: .zero, size: size))
        canvas = CanvasView(terminal: terminal)
        controller = PhoneCanvasController(canvas)
        window.rootViewController = controller
        window.isHidden = false
        window.layoutIfNeeded()
    }

    /// Begins a turn to `size` and lays out the destination, as UIKit does before the turn's animation.
    func beginTurn(to size: CGSize, transform: CGAffineTransform = .identity) -> TurnCoordinator {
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
        let terminal = host.terminal
        let startGrid = try #require(terminal.gridSize)
        var shell = Terminal(size: startGrid)
        _ = shell.write("before the turn\r\n".utf8)
        terminal.display(shell)
        let held = try #require(terminal.snapshot)
        var published: [Terminal.Size] = []
        terminal.onGridSizeChange = { published.append($0) }

        let coordinator = host.beginTurn(to: turn.to, transform: turn.transform)
        #expect(terminal.holdsGridGeometry && published.isEmpty)
        coordinator.runAnimation()
        let grid = try #require(published.first)
        #expect(published == [grid] && grid != startGrid)

        shell.resize(to: grid)
        terminal.display(shell)
        _ = shell.write("\u{1b}[Hredrawn".utf8)
        terminal.display(shell)
        #expect(terminal.holdsGridGeometry)
        #expect(terminal.snapshot?.generation == held.generation)

        coordinator.runCompletion()
        #expect(!terminal.holdsGridGeometry)
        #expect(terminal.bounds.size == host.canvas.viewportSize)
        #expect(terminal.snapshot?.generation == shell.snapshot().generation)
        #expect(published == [grid])
    }
}

/// A replay that answers the turn's resize waits with the frames after it, rather than drawing the new grid in
/// the held bounds.
@MainActor @Test func replayDuringATurnWaitsForTheTurnToEnd() throws {
    let host = TurningWindow(size: CGSize(width: 466, height: 678))
    let terminal = host.terminal
    var shell = Terminal(size: try #require(terminal.gridSize))
    _ = shell.write("before the turn\r\n".utf8)
    terminal.display(shell)
    let held = try #require(terminal.snapshot)
    let coordinator = host.beginTurn(to: CGSize(width: 678, height: 466), transform: CGAffineTransform(rotationAngle: .pi / 2))
    coordinator.runAnimation()

    shell.resize(to: try #require(terminal.gridSize))
    terminal.replaceDisplayedSnapshot(shell.snapshot(), receivedAt: nil)
    _ = shell.write("after the replay".utf8)
    terminal.display(shell)
    #expect(terminal.holdsGridGeometry)
    #expect(terminal.snapshot?.generation == held.generation)

    coordinator.runCompletion()
    #expect(!terminal.holdsGridGeometry)
    #expect(terminal.snapshot?.generation == shell.snapshot().generation)
}

/// A resize sent before the turn can answer before the turn publishes anything. Its frame isn't at the held
/// picture's size, so it waits for the turn's end too, and the turn ends on it whether it arrives before the end
/// or after.
@MainActor @Test func frameFromAResizeBeforeTheTurnWaitsForTheTurnToEnd() throws {
    for answersDuringTheTurn in [true, false] {
        let host = TurningWindow(size: CGSize(width: 466, height: 678))
        let terminal = host.terminal
        let grid = try #require(terminal.gridSize)
        var shell = Terminal(size: .init(columns: grid.columns, rows: grid.rows - 3))
        terminal.display(shell)
        let held = try #require(terminal.snapshot)
        var published: [Terminal.Size] = []
        terminal.onGridSizeChange = { published.append($0) }

        // Turning upside down keeps the canvas's size and its grid.
        let coordinator = host.beginTurn(to: CGSize(width: 466, height: 678), transform: CGAffineTransform(rotationAngle: .pi))
        shell.resize(to: grid)
        if answersDuringTheTurn {
            terminal.display(shell)
            #expect(terminal.snapshot?.generation == held.generation)
        }
        coordinator.runAnimation()
        coordinator.runCompletion()
        if !answersDuringTheTurn {
            #expect(terminal.holdsGridGeometry)
            terminal.display(shell)
        }
        #expect(!terminal.holdsGridGeometry)
        #expect(terminal.snapshot?.generation == shell.snapshot().generation)
        #expect(published.isEmpty)
    }
}

/// A turn and its reverse can coalesce into no resize at all, when the second publishes before the first goes
/// out. The shown frame is already at the grid the canvas needs, so the hold ends with the second turn.
@MainActor @Test func turnAndItsReverseEndOnTheShownFrame() throws {
    let portrait = CGSize(width: 466, height: 678), landscape = CGSize(width: 678, height: 466)
    let host = TurningWindow(size: portrait)
    let terminal = host.terminal
    let grid = try #require(terminal.gridSize)
    terminal.display(Terminal(size: grid))
    var published: [Terminal.Size] = []
    terminal.onGridSizeChange = { published.append($0) }

    let there = host.beginTurn(to: landscape, transform: CGAffineTransform(rotationAngle: .pi / 2))
    there.runAnimation()
    there.runCompletion()
    let back = host.beginTurn(to: portrait, transform: CGAffineTransform(rotationAngle: -.pi / 2))
    back.runAnimation()
    back.runCompletion()
    #expect(published.count == 2 && published.last == grid)
    #expect(!terminal.holdsGridGeometry)
    #expect(terminal.bounds.size == host.canvas.viewportSize)
}

/// A turn that ends at another grid than its animation published keeps the frames that waited, so a replay
/// among them still applies when the hold ends, even if the last grid never answers.
@MainActor @Test func framesThatWaitedOutlastANewGrid() throws {
    let host = TurningWindow(size: CGSize(width: 466, height: 678))
    let terminal = host.terminal
    var shell = Terminal(size: try #require(terminal.gridSize))
    terminal.display(shell)
    var published: [Terminal.Size] = []
    terminal.onGridSizeChange = { published.append($0) }
    let coordinator = host.beginTurn(to: CGSize(width: 678, height: 466), transform: CGAffineTransform(rotationAngle: .pi / 2))
    coordinator.runAnimation()
    shell.resize(to: try #require(terminal.gridSize))
    _ = shell.write("replayed".utf8)
    terminal.replaceDisplayedSnapshot(shell.snapshot(), receivedAt: nil)

    // The turn ends in a canvas its animation didn't lay out, so it publishes again.
    let corrected = CGSize(width: 700, height: 440)
    host.window.frame.size = corrected
    host.controller.view.frame.size = corrected
    coordinator.runCompletion()
    #expect(published.count == 2)
    #expect(terminal.holdsGridGeometry)

    // As when frameWait ends.
    host.controller.releaseHold()
    #expect(terminal.snapshot?.generation == shell.snapshot().generation)
}

/// UIKit can report a transition that neither rotates nor resizes the canvas, which needs no hold.
@MainActor @Test func transitionWithoutANewSizeDoesNotHold() throws {
    let host = TurningWindow(size: CGSize(width: 466, height: 678))
    host.terminal.display(Terminal(size: try #require(host.terminal.gridSize)))
    host.controller.viewWillTransition(to: CGSize(width: 466, height: 678), with: TurnCoordinator(targetTransform: .identity))
    #expect(!host.terminal.holdsGridGeometry)
}
#endif
