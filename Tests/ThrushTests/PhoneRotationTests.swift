#if os(iOS)
import Metal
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
    let landscape = CGSize(width: 750, height: 178)
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 860, height: 640))
    let metalView = TerminalMetalView(frame: .zero)
    let canvas: CanvasView

    init() {
        canvas = CanvasView(metalView: metalView)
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
        metalView.convert(metalView.cellRect(row: row, column: column), to: window)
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
        let deadline = ContinuousClock.now + .seconds(5)
        while metalView.submissionCount == drawn, ContinuousClock.now < deadline {
            metalView.draw(in: metalView)
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(metalView.submissionCount > drawn, "The terminal drew no frame")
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
    #expect(touched?.row == metalView.snapshot?.cursorRow)

    shell.resize(to: fitted)
    metalView.display(shell)
    try await host.drawFrame()
    #expect(metalView.convert(metalView.cursorRect, to: host.window) == waiting)
    #expect(metalView.viewport.isAtLatest && history.convert(history.bounds, to: host.window) == resting.0)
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
    // At the latest, the drawing shows the rows at rest above the screen, so this scroll goes past them.
    metalView.setHistoryOffset(metalView.viewport.offset + 3)
    #expect(metalView.viewport.lift == 0 && metalView.transform == lifted)
    try await host.drawFrame()
    #expect(metalView.transform == .identity && !drawn.isEmpty)
    #expect(drawn.allSatisfy { $0.ty == -CGFloat($0.lift) / scale }, "\(drawn)")
}

/// Output can leave a lift waiting for the frame that draws its rows just as the keyboard moves. The keyboard's move
/// still carries the terminal inside its animation, and the waiting lift by as much, so the screen rides the
/// keyboard's curve and the frame lands where the keyboard leaves it.
@MainActor @Test func keyboardMovesTheTerminalWhileALiftWaitsForItsRows() async throws {
    let host = RotationHost()
    host.window.isHidden = false
    defer { host.window.isHidden = true }
    let metalView = host.metalView
    host.showKeyboard(height: 200)
    let grid = try #require(metalView.gridSize)
    var shell = Terminal(size: grid)
    // Three rows of history, fewer than fit under the keyboard, so each new one raises the rows at rest.
    _ = shell.write(((1...grid.rows + 2).map { "Line \($0)" } + ["~/thrush % "]).joined(separator: "\r\n").utf8)
    metalView.display(shell)
    try await host.drawFrame()
    let scale = try #require(metalView.metrics).scale
    func lift() -> CGFloat { -CGFloat(metalView.viewport.lift) / scale }
    _ = shell.write("\r\n~/thrush % ".utf8)
    metalView.display(shell)
    let (shown, waiting) = (metalView.transform.ty, lift())
    try #require(shown != waiting, "The output's lift doesn't wait for its frame")

    UIView.animate(withDuration: 5) { host.showKeyboard(height: 0) }
    #expect(metalView.layer.animationKeys()?.contains("transform") == true)
    #expect(metalView.transform.ty == shown + lift() - waiting)
    try await host.drawFrame()
    #expect(metalView.transform.ty == lift())
}

/// While the keyboard moves the terminal, the screen hasn't caught up with the lift, and a frame presented on its
/// own could reach the screen ahead of it. Frames present with the transaction until the screen shows the lift, and
/// on their own once it does.
@MainActor @Test func framesPresentWithTheTransactionUntilTheScreenShowsTheLift() async throws {
    let host = RotationHost()
    host.window.isHidden = false
    defer { host.window.isHidden = true }
    let metalView = host.metalView
    host.showKeyboard(height: 200)
    var shell = Terminal(size: try #require(metalView.gridSize))
    _ = shell.write(((1..<80).map { "Line \($0)" } + ["~/thrush % "]).joined(separator: "\r\n").utf8)
    metalView.display(shell)
    try await host.drawFrame()
    func type(_ text: String) async throws {
        _ = shell.write(text.utf8)
        metalView.display(shell)
        try await host.drawFrame()
    }
    try await type("l")
    try #require(!metalView.presentsWithTransaction)

    let lift = metalView.transform.ty
    UIView.animate(withDuration: 5) { host.showKeyboard(height: 0) }
    CATransaction.flush()
    try #require(metalView.transform.ty != lift && metalView.layer.presentation()?.affineTransform().ty != metalView.transform.ty)
    try await type("s")
    #expect(metalView.presentsWithTransaction)

    metalView.layer.removeAllAnimations()
    CATransaction.flush()
    try await type(" -l")
    #expect(!metalView.presentsWithTransaction)
}

/// When the keyboard rises over a full-screen program, a shorter answer arrives with no history above it and would
/// lower the lift while the additive curve is still moving. It waits until the lift's transaction finishes, and a
/// later redraw replaces it, while a shell shrink keeps its lift via history and shows at once.
@MainActor @Test func fullScreenShrinkWaitsForTheLiftAnimationWhileShellShrinkDoesNot() async throws {
    let host = RotationHost()
    host.window.isHidden = false
    defer { host.window.isHidden = true }
    let metalView = host.metalView
    let tall = try #require(metalView.gridSize)

    var fullScreen = Terminal(size: tall)
    _ = fullScreen.write(("\u{1b}[?1049h" + (1...tall.rows).map { "Row \($0)" }.joined(separator: "\r\n")).utf8)
    metalView.display(fullScreen)
    try await host.drawFrame()

    UIView.animate(withDuration: 5) { host.showKeyboard(height: 200) }
    CATransaction.flush()
    let short = try #require(metalView.gridSize)
    try #require(short.rows < tall.rows && metalView.viewport.lift > 0 && metalView.transform.ty < 0)

    fullScreen.resize(to: short)
    metalView.display(fullScreen)
    _ = fullScreen.write("\u{1b}[H\u{1b}[2JRedrawn header".utf8)
    metalView.display(fullScreen)
    #expect(metalView.snapshot?.size == tall)
    #expect(metalView.transform.ty < 0)

    metalView.layer.removeAllAnimations()
    CATransaction.flush()
    try await host.drawFrame()
    #expect(metalView.snapshot?.size == short)
    #expect(metalView.snapshot?.rows[0].text == "Redrawn header")
    #expect(metalView.transform == .identity && metalView.presentsWithTransaction)

    // A shell with history keeps its lift across the shrink, so its answer isn't held.
    host.showKeyboard(height: 0)
    var shell = Terminal(size: tall)
    _ = shell.write(((1...(tall.rows + 30)).map { "Line \($0)" } + ["~/thrush % "]).joined(separator: "\r\n").utf8)
    metalView.display(shell)
    try await host.drawFrame()

    UIView.animate(withDuration: 5) { host.showKeyboard(height: 200) }
    CATransaction.flush()
    shell.resize(to: short)
    metalView.display(shell)
    #expect(metalView.snapshot?.size == short)
    metalView.layer.removeAllAnimations()
}

/// A frame waiting on a lift animation always shows when the curve is interrupted: backgrounding, leaving its window,
/// starting a scroll, starting a turn, reversing the keyboard mid-curve, or hitting the liftWait backstop.
@MainActor @Test func heldLiftFrameAlwaysReleasesWhenInterrupted() async throws {
    func startHeldLift(liftWait: Duration = PhoneCanvasController.frameWait) async throws
        -> (host: RotationHost, terminal: Terminal, tall: Terminal.Size, short: Terminal.Size)
    {
        let host = RotationHost()
        host.window.isHidden = false
        let metalView = host.metalView
        metalView.liftWait = liftWait
        let tall = try #require(metalView.gridSize)
        var terminal = Terminal(size: tall)
        _ = terminal.write(("\u{1b}[?1049h" + (1...tall.rows).map { "Row \($0)" }.joined(separator: "\r\n")).utf8)
        metalView.display(terminal)
        try await host.drawFrame()
        UIView.animate(withDuration: 5) { host.showKeyboard(height: 200) }
        CATransaction.flush()
        let short = try #require(metalView.gridSize)
        terminal.resize(to: short)
        metalView.display(terminal)
        try #require(metalView.snapshot?.size == tall)
        return (host, terminal, tall, short)
    }

    // Going to the background.
    do {
        let state = try await startHeldLift()
        defer { state.host.window.isHidden = true }
        state.host.metalView.setDrawingVisible(false)
        #expect(state.host.metalView.snapshot?.size == state.short)
    }

    // Leaving its window.
    do {
        let state = try await startHeldLift()
        defer { state.host.window.isHidden = true }
        state.host.canvas.removeFromSuperview()
        #expect(state.host.metalView.snapshot?.size == state.short)
    }

    // Starting a scroll.
    do {
        let state = try await startHeldLift()
        defer { state.host.window.isHidden = true }
        state.host.metalView.updateViewport { $0.beginScroll(toward: -1, programTakesScrolling: true) }
        #expect(state.host.metalView.snapshot?.size == state.short)
        #expect(state.host.metalView.layer.animationKeys()?.contains(where: { $0.hasPrefix("transform") }) != true)
    }

    // Starting a turn hands the waiting frame to the turn's hold.
    do {
        let state = try await startHeldLift()
        defer { state.host.window.isHidden = true }
        state.host.canvas.beginHold()
        #expect(state.host.metalView.snapshot?.size == state.tall)
        state.host.metalView.layer.removeAllAnimations()
        CATransaction.flush()
        state.host.canvas.endHold()
        #expect(state.host.metalView.snapshot?.size == state.short)
    }

    // Reversing the keyboard mid-curve replaces the stale shrunk frame and shows the restored one when the curve ends.
    do {
        var state = try await startHeldLift()
        defer { state.host.window.isHidden = true }
        UIView.animate(withDuration: 5) { state.host.showKeyboard(height: 0) }
        CATransaction.flush()
        state.terminal.resize(to: state.tall)
        _ = state.terminal.write("\u{1b}[H\u{1b}[2JRestored".utf8)
        state.host.metalView.display(state.terminal)
        state.host.metalView.layer.removeAllAnimations()
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(20))
        #expect(state.host.metalView.snapshot?.size == state.tall)
        #expect(state.host.metalView.snapshot?.rows[0].text == "Restored")
    }

    // Backstop releases if the animation never ends on its own.
    do {
        let state = try await startHeldLift(liftWait: .milliseconds(50))
        defer { state.host.window.isHidden = true }
        try await Task.sleep(for: .milliseconds(150))
        #expect(state.host.metalView.snapshot?.size == state.short)
        #expect(state.host.metalView.layer.animationKeys()?.contains(where: { $0.hasPrefix("transform") }) != true)
    }
}

/// If a replay waits on a lift curve and a plain frame arrives after the curve stops (before the transaction releases
/// it) or through `presentFinal`, the plain frame folds into the waiting replay so its replace semantics and earlier
/// receipt survive.
@MainActor @Test func heldReplayFoldsIntoAPlainFrameArrivingBeforeRelease() async throws {
    func startHeldReplay(receipt: CFTimeInterval) async throws
        -> (host: RotationHost, terminal: Terminal, short: Terminal.Size)
    {
        let host = RotationHost()
        host.window.isHidden = false
        let metalView = host.metalView
        let tall = try #require(metalView.gridSize)
        var terminal = Terminal(size: tall)
        _ = terminal.write(("\u{1b}[?1049h" + (1...tall.rows).map { "Row \($0)" }.joined(separator: "\r\n")).utf8)
        metalView.display(terminal)
        try await host.drawFrame()
        let rowSelection = Selection(anchor: .init(row: 0, column: 0), head: .init(row: 0, column: 4))
        metalView.updateViewport { $0.selection = rowSelection }
        try #require(metalView.viewport.selection == rowSelection && metalView.received == nil)

        UIView.animate(withDuration: 5) { host.showKeyboard(height: 200) }
        CATransaction.flush()
        let short = try #require(metalView.gridSize)
        try #require(short.rows < tall.rows && metalView.viewport.lift > 0)

        terminal.resize(to: short)
        metalView.replaceDisplayedSnapshot(terminal.snapshot(), receivedAt: receipt, keepingPreviousShell: true)
        try #require(metalView.snapshot?.size == tall && metalView.viewport.selection == rowSelection && metalView.received == nil)
        return (host, terminal, short)
    }

    // Animation ends, and a plain frame arrives before the transaction's completion releases the waiting replay.
    do {
        var state = try await startHeldReplay(receipt: 1.25)
        defer { state.host.window.isHidden = true }
        let metalView = state.host.metalView
        metalView.layer.removeAllAnimations()
        _ = state.terminal.write("\u{1b}[2;1H\u{1b}[2KPlain update".utf8)
        metalView.display(state.terminal.snapshot(), receivedAt: 2.50)
        #expect(metalView.snapshot?.size == state.short)
        #expect(metalView.snapshot?.rows[1].text == "Plain update")
        #expect(metalView.viewport.selection == nil)
        #expect(metalView.received == 1.25)
        CATransaction.flush()
        #expect(metalView.snapshot?.rows[1].text == "Plain update")
        #expect(metalView.viewport.selection == nil)
    }

    // `presentFinal` arriving mid-curve also folds the waiting replay instead of dropping it.
    do {
        var state = try await startHeldReplay(receipt: 3.25)
        defer { state.host.window.isHidden = true }
        let metalView = state.host.metalView
        var presentedReceipt: Double?
        metalView.onFrame = { presentedReceipt = $0.receivedAt }
        _ = state.terminal.write("\u{1b}[2;1H\u{1b}[2KFinal update".utf8)
        let drawn = metalView.submissionCount
        let presentTask = Task { await metalView.presentFinal(state.terminal.snapshot()) }
        let deadline = ContinuousClock.now + .seconds(5)
        while metalView.submissionCount == drawn, ContinuousClock.now < deadline {
            metalView.draw(in: metalView)
            try await Task.sleep(for: .milliseconds(10))
        }
        await presentTask.value
        #expect(metalView.snapshot?.size == state.short)
        #expect(metalView.snapshot?.rows[1].text == "Final update")
        #expect(metalView.viewport.selection == nil)
        #expect(presentedReceipt == 3.25)
        #expect(metalView.layer.animationKeys()?.contains(where: { $0.hasPrefix("transform") }) != true)
    }
}

/// With the keyboard up, the lift raises the rows at rest past the canvas's top. Their links aren't on the canvas, so
/// the rotor leaves them out, and a drag above the canvas reaches only the first row it shows.
@MainActor @Test func rowsTheLiftRaisesPastTheCanvasHaveNoLinksOrCells() throws {
    let host = RotationHost()
    let metalView = host.metalView
    host.showKeyboard(height: 200)
    var shell = Terminal(size: try #require(metalView.gridSize))
    let named = "\u{1b}]8;;https://example.com/named\u{1b}\\named\u{1b}]8;;\u{1b}\\"
    _ = shell.write(((1..<80).map { "\($0) https://example.com/\($0) \(named)" } + ["~/thrush % "])
        .joined(separator: "\r\n").utf8)
    metalView.display(shell)
    let first = metalView.viewport.firstRowOnCanvas
    try #require(first > 0, "The lift raises no rows past the canvas's top")

    let rows = metalView.visibleLinks().flatMap(\.runs).map(\.row)
    #expect(rows.min() == first, "Links on rows \(Set(rows).sorted())")
    let above = metalView.convert(CGPoint(x: 20, y: -20), from: host.canvas)
    #expect(metalView.cell(at: above)?.row == first)
}

/// A frame that presents in the transaction waits for the frame before it, which presents straight from the GPU,
/// so that earlier frame can't reach the screen after it. Opening Vim with the keyboard up draws the command line
/// with the shell's lift and then Vim's page without it, and Vim's page must be what stays on screen.
@MainActor @Test func presentingTheOtherWayWaitsForTheFrameBefore() async throws {
    let host = RotationHost()
    let metalView = host.metalView
    host.showKeyboard(height: 200)
    var shell = try host.showShell()
    try await host.drawFrame()
    _ = shell.write("vim".utf8)
    metalView.display(shell)
    try await host.drawFrame()
    #expect(!metalView.presentsWithTransaction && metalView.transform.ty < 0)

    // The GPU holds the next frame until the gate opens, as a slow one would.
    let queue = try #require(metalView.lastFrameCommands).commandQueue
    let gate = try #require(queue.device.makeSharedEvent())
    defer { gate.signaledValue = 1 }
    let held = try #require(queue.makeCommandBuffer())
    held.encodeWaitForEvent(gate, value: 1)
    held.commit()
    let drawn = metalView.submissionCount
    _ = shell.write(" note.txt".utf8)
    metalView.display(shell)
    metalView.draw(in: metalView)
    let earlier = try #require(metalView.lastFrameCommands)
    try #require(metalView.submissionCount == drawn + 1 && !metalView.presentsWithTransaction)
    var earlierStatus: MTLCommandBufferStatus?
    metalView.onFrameSubmitted = { _, _, _ in earlierStatus = earlier.status }
    _ = shell.write("\r\n\u{1b}[?1049h\u{1b}[H\u{1b}[2J~".utf8)
    metalView.display(shell)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { gate.signaledValue = 1 }
    metalView.draw(in: metalView)
    #expect(metalView.submissionCount == drawn + 2 && metalView.presentsWithTransaction && metalView.transform == .identity)
    #expect(earlierStatus == .completed, "The frame before was \(earlierStatus.map { "\($0.rawValue)" } ?? "not drawn")")
}

/// A turn with the keyboard up keeps the cursor just above the key row while the old grid is held, and leaves it
/// there when the program answers with the new one.
@MainActor @Test func turningWithTheKeyboardUpKeepsTheCursorAboveTheKeyRow() async throws {
    let portrait = (size: CGSize(width: 402, height: 700), keyboard: CGFloat(300))
    let landscape = (size: CGSize(width: 750, height: 400), keyboard: CGFloat(180))
    for (from, to) in [(landscape, portrait), (portrait, landscape)] {
        let host = RotationHost()
        let metalView = host.metalView
        host.resize(to: from.size)
        host.showKeyboard(height: from.keyboard)
        var shell = try host.showShell()
        try await host.drawFrame()
        func cursor() -> CGRect { metalView.convert(metalView.cursorRect, to: host.window) }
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
        shell.resize(to: try #require(metalView.gridSize))
        metalView.display(shell)
        try await host.drawFrame()
        #expect(abs(cursor().maxY - held.maxY) < 0.5, "The cursor moved from \(held.maxY) to \(cursor().maxY)")
        expectAboveTheKeyRow(cursor(), "After the answer")
    }
}

/// Selection handles clip at the canvas's padding like the rows they mark, so a row the lift took above it shows none.
/// They move with the frame that moves the rows, so a scroll that brings the row back shows them on it.
@MainActor @Test func selectionHandlesClipWithTheirRows() async throws {
    let host = RotationHost()
    let metalView = host.metalView
    host.showKeyboard(height: 200)
    _ = try host.showShell()
    try await host.drawFrame()
    let history = metalView.historyScrollView
    history.selectAccessibleLine(0)
    let targets = history.subviews.filter { $0.subviews.contains { $0 is any UITextSelectionHandleView } }
    #expect(targets.count == 2 && targets.allSatisfy(\.isHidden))
    history.selectAccessibleLine(try #require(metalView.snapshot).cursorRow)
    #expect(targets.allSatisfy { !$0.isHidden })

    history.selectAccessibleLine(0)
    // Past the rows at rest, the scroll brings new rows and the selected one with them.
    metalView.setHistoryOffset(metalView.viewport.offset + 3)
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

/// A shorter canvas lifts the held grid, so the cursor stays in view while the turn holds the old grid.
@MainActor @Test func rotatingLiveCanvasKeepsTheHeldCursorInView() throws {
    let host = RotationHost()
    let metalView = host.metalView
    let portraitGrid = try #require(metalView.gridSize)
    var shell = Terminal(size: portraitGrid)
    let output = (1..<(portraitGrid.rows - 1)).map { "Compile unit \($0)" } + ["Build complete.", "~/thrush % "]
    _ = shell.write(output.joined(separator: "\r\n").utf8)
    metalView.display(shell)
    let cursor = try #require(metalView.snapshot).cursorRow
    #expect(cursor == portraitGrid.rows - 1)
    let sourceCursor = metalView.cursorRect
    let sourceDrawable = metalView.drawableSize
    let portraitViewport = host.usableRect
    #expect(host.canvas.viewportSize == portraitViewport.size)
    #expect(host.usableRect.contains(metalView.convert(sourceCursor, to: host.window)))
    #expect(sourceCursor.maxY > host.landscape.height)

    host.canvas.beginHold()
    host.resize(to: host.landscape)
    #expect(host.canvas.viewportSize == host.usableRect.size)
    #expect(host.usableRect.height < portraitViewport.height)
    #expect(metalView.gridSize == portraitGrid)
    #expect(metalView.drawableSize == sourceDrawable)
    #expect(metalView.cursorRect == sourceCursor)
    #expect(metalView.viewport.isAtLatest)
    let heldCursor = metalView.convert(metalView.cursorRect, to: host.window)
    #expect(host.usableRect.contains(heldCursor))
    #expect(host.usableRect.contains(host.cellInWindow(row: cursor - 1)))

    host.canvas.endHold()
    host.canvas.layoutIfNeeded()
    let settled = try #require(metalView.gridSize)
    #expect(settled.rows < portraitGrid.rows && settled.columns > portraitGrid.columns)
    #expect(metalView.bounds.size == host.canvas.viewportSize)
    host.resize(to: host.portrait)
    #expect(metalView.gridSize == portraitGrid)
}

/// The previous shell's rows stay in history above the live screen even as the canvas grows.
@MainActor @Test func growingReplacementShellKeepsItsPromptBelowItsOwnHistory() async throws {
    let host = RotationHost()
    let metalView = host.metalView
    host.resize(to: host.landscape)
    let size = try #require(metalView.gridSize)
    var shell = Terminal(size: size)
    _ = shell.write(String(repeating: "previous\r\n", count: 60).utf8)
    shell.startNewShell(at: size)
    let rows = Array(repeating: "fresh", count: size.rows + 2) + ["new$ "]
    _ = shell.write(rows.joined(separator: "\r\n").utf8)
    metalView.replaceDisplayedSnapshot(shell.snapshot(), receivedAt: nil, keepingPreviousShell: true)
    #expect(shell.snapshot().currentShellHistoryCount == 3)
    #expect(metalView.historyCount > shell.snapshot().currentShellHistoryCount)

    host.canvas.beginHold()
    host.resize(to: host.portrait)
    // The wait brings history into the drawing, and its lift moves with the frame that draws it.
    try await host.drawFrame()
    let held = metalView.convert(metalView.cursorRect, to: host.window)
    #expect(metalView.publishHeldGrid(for: host.canvas.viewportSize))
    let destination = try #require(metalView.gridSize)
    metalView.onHeldGridReady = { host.canvas.endHold() }
    shell.resize(to: destination)
    metalView.replaceDisplayedSnapshot(shell.snapshot(), receivedAt: nil)
    #expect(!metalView.holdsGridGeometry)
    try await host.drawFrame()
    #expect(metalView.convert(metalView.cursorRect, to: host.window) == held)
    let displayed = try #require(metalView.snapshot)
    #expect(displayed.rows[displayed.cursorRow].text == "new$ ")
    #expect(displayed.history.contains { $0.text == "previous" })
}

/// A taller grid pulls history back above a cursor on the bottom row, so the held source
/// frame waits where the resized frame will draw the prompt.
@MainActor @Test func growingTurnHoldsThePromptWhereTheTallerGridPullsIt() throws {
    // A little history all comes back, and plenty of it fills the taller grid.
    for lines in [19, 60] {
        let host = RotationHost()
        let metalView = host.metalView
        host.resize(to: host.landscape)
        let landscapeGrid = try #require(metalView.gridSize)
        var shell = Terminal(size: landscapeGrid)
        _ = shell.write(((1..<lines).map { "Line \($0)" } + ["~/thrush % "]).joined(separator: "\r\n").utf8)
        metalView.display(shell)
        #expect(metalView.snapshot?.cursorRow == landscapeGrid.rows - 1)

        host.canvas.beginHold()
        host.resize(to: host.portrait)
        let held = metalView.convert(metalView.cursorRect, to: host.window)
        #expect(host.usableRect.contains(held))

        host.canvas.endHold()
        host.canvas.layoutIfNeeded()
        shell.resize(to: try #require(metalView.gridSize))
        metalView.display(shell)
        let settled = metalView.convert(metalView.cursorRect, to: host.window)
        #expect(metalView.snapshot?.rows[metalView.snapshot!.cursorRow].text.hasPrefix("~/thrush %") == true)
        #expect(settled == held, "\(lines) lines held the prompt at \(held.minY), settled at \(settled.minY)")
    }
}

@MainActor @Test func rotatingScrolledCanvasKeepsTheFirstVisibleHistoryRowsInPlace() throws {
    let host = RotationHost()
    let metalView = host.metalView
    let portraitGrid = try #require(metalView.gridSize)
    var shell = Terminal(size: portraitGrid)
    _ = shell.write((1...(portraitGrid.rows + 8)).map { "Log entry \($0)" }.joined(separator: "\r\n").utf8)
    metalView.display(shell)
    metalView.setHistoryOffset(5)
    let visibleRows = try #require(metalView.snapshot).rows.prefix(3).map(\.text)
    #expect(visibleRows == ["Log entry 4", "Log entry 5", "Log entry 6"])
    let firstCell = host.cellInWindow(row: 0)
    #expect(!firstCell.isEmpty)

    host.canvas.beginHold()
    host.resize(to: host.landscape)
    #expect(host.canvas.viewportSize == host.usableRect.size)
    #expect(metalView.gridSize == portraitGrid)
    #expect(metalView.viewport.offset == 5)
    #expect(metalView.snapshot?.rows.prefix(3).map(\.text) == visibleRows)
    #expect(host.cellInWindow(row: 0) == firstCell)
    #expect(host.usableRect.contains(firstCell))
    #expect(host.usableRect.contains(host.cellInWindow(row: 2)))

    host.canvas.endHold()
    host.canvas.layoutIfNeeded()
    #expect(metalView.bounds.size == host.usableRect.size)
}

/// Drawing the source grid in the destination bounds would show its top rows for a frame.
/// The canvas keeps the held frame until the terminal delivers the destination grid.
@MainActor @Test func heldCanvasMovesToTheDestinationWithItsFirstResizedFrame() async throws {
    let host = RotationHost()
    let metalView = host.metalView
    let portraitGrid = try #require(metalView.gridSize)
    var shell = Terminal(size: portraitGrid)
    let output = (1..<(portraitGrid.rows - 1)).map { "Compile unit \($0)" } + ["Build complete.", "~/thrush % "]
    _ = shell.write(output.joined(separator: "\r\n").utf8)
    metalView.display(shell)
    var emitted: [Terminal.Size] = []
    metalView.onGridSizeChange = { emitted.append($0) }
    var ready = 0
    metalView.onHeldGridReady = {
        ready += 1
        host.canvas.endHold()
    }

    host.canvas.beginHold()
    host.resize(to: host.landscape)
    let heldBounds = metalView.bounds
    let heldCursor = metalView.convert(metalView.cursorRect, to: host.window)
    #expect(metalView.publishHeldGrid(for: host.canvas.viewportSize))
    let settled = try #require(emitted.first)
    #expect(emitted == [settled] && metalView.gridSize == settled)
    #expect(settled.rows < portraitGrid.rows && settled.columns > portraitGrid.columns)
    host.canvas.layoutIfNeeded()
    #expect(metalView.holdsGridGeometry && metalView.bounds == heldBounds)
    #expect(metalView.convert(metalView.cursorRect, to: host.window) == heldCursor)

    _ = shell.write("l".utf8)
    metalView.display(shell)
    #expect(ready == 0 && metalView.holdsGridGeometry && metalView.bounds == heldBounds)

    shell.resize(to: settled)
    metalView.display(shell)
    #expect(ready == 1 && !metalView.holdsGridGeometry)
    #expect(metalView.bounds.size == host.canvas.viewportSize)
    #expect(emitted == [settled])
    try await host.drawFrame()
    let cursor = metalView.convert(metalView.cursorRect, to: host.window)
    #expect(host.usableRect.contains(cursor))
    #expect(abs(cursor.maxY - heldCursor.maxY) < cursor.height)
}

@MainActor @Test func heldCanvasReleasesWhenTheConnectionSendsNoResizedFrame() async throws {
    let host = RotationHost()
    let controller = PhoneCanvasController(host.canvas)
    controller.loadViewIfNeeded()
    let metalView = host.metalView
    metalView.display(Terminal(size: try #require(metalView.gridSize)))
    host.canvas.beginHold()
    host.resize(to: host.landscape)
    controller.finishHold()
    #expect(metalView.holdsGridGeometry)
    try await Task.sleep(for: PhoneCanvasController.frameWait * 2)
    #expect(!metalView.holdsGridGeometry)
    #expect(metalView.bounds.size == host.canvas.viewportSize)
}

/// The release is armed before the grid goes out, so a frame that answers at once ends the hold.
@MainActor @Test func heldCanvasReleasesOnAFrameThatAnswersAtOnce() throws {
    let host = RotationHost()
    let controller = PhoneCanvasController(host.canvas)
    controller.loadViewIfNeeded()
    let metalView = host.metalView
    var shell = Terminal(size: try #require(metalView.gridSize))
    metalView.display(shell)
    metalView.onGridSizeChange = { size in
        shell.resize(to: size)
        metalView.display(shell)
    }
    host.canvas.beginHold()
    host.resize(to: host.landscape)
    controller.finishHold()
    #expect(!metalView.holdsGridGeometry)
    #expect(metalView.bounds.size == host.canvas.viewportSize)
    #expect(metalView.snapshot?.size == metalView.gridSize)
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

    /// Begins a turn to `size` and lays out the destination, as UIKit does before the turn's animation. A host that
    /// animates its own layout leaves the canvas at `canvasSize` for now.
    func beginTurn(to size: CGSize, transform: CGAffineTransform = .identity,
                   canvas canvasSize: CGSize? = nil) -> TurnCoordinator {
        let coordinator = TurnCoordinator(targetTransform: transform)
        controller.viewWillTransition(to: size, with: coordinator)
        window.frame.size = size
        layOutCanvas(canvasSize ?? size)
        return coordinator
    }

    /// Lays the canvas out at `size`, as a host's animation does on each of its frames.
    func layOutCanvas(_ size: CGSize) {
        controller.view.frame.size = size
        window.layoutIfNeeded()
    }

    /// Waits until the hold ends, which it can do on its own after the turn's duration or frameWait.
    func waitForTheHoldToEnd() async throws {
        let deadline = ContinuousClock.now + PhoneCanvasController.frameWait * 3
        while metalView.holdsGridGeometry, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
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
        let held = try #require(metalView.snapshot)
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
        #expect(metalView.snapshot?.generation == held.generation)

        coordinator.runCompletion()
        #expect(!metalView.holdsGridGeometry)
        #expect(metalView.bounds.size == host.canvas.viewportSize)
        #expect(metalView.snapshot?.generation == shell.snapshot().generation)
        #expect(published == [grid])
    }
}

/// A turn's completion can come seconds late while the keyboard's process is busy, so the turn ends once its
/// duration has passed. By then the new grid has gone out and its frame shows, rather than the old grid clipped
/// or narrow in the new canvas. The completion that comes later changes nothing.
@MainActor @Test func turnEndsAfterItsDurationWhenItsCompletionIsLate() async throws {
    let portrait = CGSize(width: 466, height: 678), landscape = CGSize(width: 678, height: 466)
    for (from, to) in [(landscape, portrait), (portrait, landscape)] {
        for keyboard in [CGFloat(0), 200] {
            let host = TurningWindow(size: from)
            let metalView = host.metalView
            host.canvas.showKeyboard(height: keyboard)
            var shell = Terminal(size: try #require(metalView.gridSize))
            metalView.display(shell)
            var published: [Terminal.Size] = []
            metalView.onGridSizeChange = { grid in
                published.append(grid)
                shell.resize(to: grid)
                metalView.display(shell)
            }

            let coordinator = host.beginTurn(to: to, transform: CGAffineTransform(rotationAngle: .pi / 2))
            coordinator.runAnimation()
            #expect(metalView.holdsGridGeometry)
            try await host.waitForTheHoldToEnd()
            let columns = try #require(TurningWindow(size: to).metalView.gridSize).columns
            #expect(published.count == 1 && published.first?.columns == columns,
                    "Turning to \(to) with a \(keyboard) pt keyboard published \(published)")
            #expect(!metalView.holdsGridGeometry && metalView.bounds.size == host.canvas.viewportSize,
                    "Turning to \(to) with a \(keyboard) pt keyboard shows \(metalView.bounds.size) in \(host.canvas.viewportSize)")

            coordinator.runCompletion()
            #expect(published.count == 1 && !metalView.holdsGridGeometry)
        }
    }
}

/// A host can animate its own layout through a turn, frame by frame, so its canvas passes through sizes between
/// the two orientations and can still be between them when the turn ends. A canvas that filled its window waits to
/// fill it again, so the program gets one resize, with the columns it lands at.
@MainActor @Test func turnWaitsForAHostsAnimationToLandTheCanvas() throws {
    let portrait = CGSize(width: 466, height: 678), landscape = CGSize(width: 678, height: 466)
    for keyboard in [CGFloat(0), 200] {
        let host = TurningWindow(size: landscape)
        let metalView = host.metalView
        host.canvas.showKeyboard(height: keyboard)
        metalView.display(Terminal(size: try #require(metalView.gridSize)))
        var published: [Terminal.Size] = []
        metalView.onGridSizeChange = { published.append($0) }

        let coordinator = host.beginTurn(to: portrait, transform: CGAffineTransform(rotationAngle: -.pi / 2),
                                         canvas: landscape)
        coordinator.runAnimation()
        host.layOutCanvas(CGSize(width: 616, height: 510))
        host.layOutCanvas(CGSize(width: 544, height: 560))
        coordinator.runCompletion()
        #expect(published.isEmpty && metalView.holdsGridGeometry,
                "With a \(keyboard) pt keyboard, the canvas between orientations published \(published)")

        host.layOutCanvas(portrait)
        let columns = try #require(TurningWindow(size: portrait).metalView.gridSize).columns
        #expect(published.count == 1 && published.first?.columns == columns,
                "With a \(keyboard) pt keyboard, the landed canvas published \(published)")
    }
}

/// A host can lay its canvas out short of the window after a turn, as beside a sidebar. The turn stops waiting
/// for the canvas to fill its window frameWait after its completion, and publishes the grid the canvas has.
@MainActor @Test func turnStopsWaitingForTheCanvasToFillItsWindow() async throws {
    let portrait = CGSize(width: 466, height: 678), landscape = CGSize(width: 678, height: 466)
    let host = TurningWindow(size: portrait)
    let metalView = host.metalView
    metalView.display(Terminal(size: try #require(metalView.gridSize)))
    var published: [Terminal.Size] = []
    metalView.onGridSizeChange = { published.append($0) }

    let beside = CGSize(width: 400, height: landscape.height)
    let coordinator = host.beginTurn(to: landscape, transform: CGAffineTransform(rotationAngle: .pi / 2), canvas: beside)
    coordinator.runAnimation()
    coordinator.runCompletion()
    #expect(published.isEmpty)
    try await host.waitForTheHoldToEnd()
    let columns = try #require(TurningWindow(size: beside).metalView.gridSize).columns
    #expect(published.count == 1 && published.first?.columns == columns, "Published \(published)")
    #expect(!metalView.holdsGridGeometry && metalView.bounds.size == host.canvas.viewportSize)
}

/// A replay that answers the turn's resize waits with the frames after it, rather than drawing the new grid in
/// the held bounds.
@MainActor @Test func replayDuringATurnWaitsForTheTurnToEnd() throws {
    let host = TurningWindow(size: CGSize(width: 466, height: 678))
    let metalView = host.metalView
    var shell = Terminal(size: try #require(metalView.gridSize))
    _ = shell.write("before the turn\r\n".utf8)
    metalView.display(shell)
    let held = try #require(metalView.snapshot)
    let coordinator = host.beginTurn(to: CGSize(width: 678, height: 466), transform: CGAffineTransform(rotationAngle: .pi / 2))
    coordinator.runAnimation()

    shell.resize(to: try #require(metalView.gridSize))
    metalView.replaceDisplayedSnapshot(shell.snapshot(), receivedAt: nil)
    _ = shell.write("after the replay".utf8)
    metalView.display(shell)
    #expect(metalView.holdsGridGeometry)
    #expect(metalView.snapshot?.generation == held.generation)

    coordinator.runCompletion()
    #expect(!metalView.holdsGridGeometry)
    #expect(metalView.snapshot?.generation == shell.snapshot().generation)
}

/// A resize sent before the turn can answer before the turn publishes anything. Its frame isn't at the held
/// picture's size, so it waits for the turn's end too, and the turn ends on it whether it arrives before the end
/// or after.
@MainActor @Test func frameFromAResizeBeforeTheTurnWaitsForTheTurnToEnd() throws {
    for answersDuringTheTurn in [true, false] {
        let host = TurningWindow(size: CGSize(width: 466, height: 678))
        let metalView = host.metalView
        let grid = try #require(metalView.gridSize)
        var shell = Terminal(size: .init(columns: grid.columns, rows: grid.rows - 3))
        metalView.display(shell)
        let held = try #require(metalView.snapshot)
        var published: [Terminal.Size] = []
        metalView.onGridSizeChange = { published.append($0) }

        // Turning upside down keeps the canvas's size and its grid.
        let coordinator = host.beginTurn(to: CGSize(width: 466, height: 678), transform: CGAffineTransform(rotationAngle: .pi))
        shell.resize(to: grid)
        if answersDuringTheTurn {
            metalView.display(shell)
            #expect(metalView.snapshot?.generation == held.generation)
        }
        coordinator.runAnimation()
        coordinator.runCompletion()
        if !answersDuringTheTurn {
            #expect(metalView.holdsGridGeometry)
            metalView.display(shell)
        }
        #expect(!metalView.holdsGridGeometry)
        #expect(metalView.snapshot?.generation == shell.snapshot().generation)
        #expect(published.isEmpty)
    }
}

/// A turn and its reverse can coalesce into no resize at all, when the second publishes before the first goes
/// out. The shown frame is already at the grid the canvas needs, so the hold ends with the second turn.
@MainActor @Test func turnAndItsReverseEndOnTheShownFrame() throws {
    let portrait = CGSize(width: 466, height: 678), landscape = CGSize(width: 678, height: 466)
    let host = TurningWindow(size: portrait)
    let metalView = host.metalView
    let grid = try #require(metalView.gridSize)
    metalView.display(Terminal(size: grid))
    var published: [Terminal.Size] = []
    metalView.onGridSizeChange = { published.append($0) }

    let there = host.beginTurn(to: landscape, transform: CGAffineTransform(rotationAngle: .pi / 2))
    there.runAnimation()
    there.runCompletion()
    let back = host.beginTurn(to: portrait, transform: CGAffineTransform(rotationAngle: -.pi / 2))
    back.runAnimation()
    back.runCompletion()
    #expect(published.count == 2 && published.last == grid)
    #expect(!metalView.holdsGridGeometry)
    #expect(metalView.bounds.size == host.canvas.viewportSize)
}

/// A turn that ends at another grid than its animation published keeps the frames that waited, so a replay
/// among them still applies when the hold ends, even if the last grid never answers.
@MainActor @Test func framesThatWaitedOutlastANewGrid() throws {
    let host = TurningWindow(size: CGSize(width: 466, height: 678))
    let metalView = host.metalView
    var shell = Terminal(size: try #require(metalView.gridSize))
    metalView.display(shell)
    var published: [Terminal.Size] = []
    metalView.onGridSizeChange = { published.append($0) }
    let coordinator = host.beginTurn(to: CGSize(width: 678, height: 466), transform: CGAffineTransform(rotationAngle: .pi / 2))
    coordinator.runAnimation()
    shell.resize(to: try #require(metalView.gridSize))
    _ = shell.write("replayed".utf8)
    metalView.replaceDisplayedSnapshot(shell.snapshot(), receivedAt: nil)

    // The turn ends in a canvas its animation didn't lay out, so it publishes again.
    let corrected = CGSize(width: 700, height: 440)
    host.window.frame.size = corrected
    host.controller.view.frame.size = corrected
    coordinator.runCompletion()
    #expect(published.count == 2)
    #expect(metalView.holdsGridGeometry)

    // As when frameWait ends.
    host.controller.releaseHold()
    #expect(metalView.snapshot?.generation == shell.snapshot().generation)
}

/// UIKit can report a transition that neither rotates nor resizes the canvas, which needs no hold.
@MainActor @Test func transitionWithoutANewSizeDoesNotHold() throws {
    let host = TurningWindow(size: CGSize(width: 466, height: 678))
    host.metalView.display(Terminal(size: try #require(host.metalView.gridSize)))
    host.controller.viewWillTransition(to: CGSize(width: 466, height: 678), with: TurnCoordinator(targetTransform: .identity))
    #expect(!host.metalView.holdsGridGeometry)
}
#endif
