#if os(iOS)
import Testing
import ThrushCore
@testable import Thrush
import UIKit

/// UIKit supplies the geometry between the canvas's safe top and its bottom, which no keyboard covers here.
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

}

/// The keyboard covers the canvas's bottom without changing the grid. At the latest the terminal rises just
/// enough to keep the cursor above it, and cells convert through the lift, while the history scroll view stays
/// where it is. A cursor higher up stays where it is.
@MainActor @Test func keyboardLiftsTheScreenWithoutChangingTheGrid() throws {
    let host = RotationHost()
    let terminal = host.terminal
    let grid = try #require(terminal.gridSize)
    var resized: [Terminal.Size] = []
    terminal.onGridSizeChange = { resized.append($0) }
    var shell = Terminal(size: grid)
    _ = shell.write(((1..<80).map { "Line \($0)" } + ["~/thrush % "]).joined(separator: "\r\n").utf8)
    terminal.display(shell)
    let history = terminal.historyScrollView
    #expect(history.superview === host.canvas)
    let resting = (history.convert(history.bounds, to: host.window), terminal.bounds)
    let cursor = terminal.convert(terminal.cursorRect, to: host.window)
    let keyboard: CGFloat = 200
    let edge = host.canvas.convert(CGPoint(x: 0, y: host.canvas.bounds.maxY - keyboard), to: host.window).y

    terminal.layoutViewport(height: host.canvas.viewportSize.height, inset: keyboard)
    let lifted = terminal.convert(terminal.cursorRect, to: host.window)
    #expect(lifted.maxY <= edge && lifted.maxY > edge - lifted.height, "the cursor ends at \(lifted.maxY) over \(edge)")
    #expect(terminal.gridSize == grid && resized.isEmpty && terminal.bounds == resting.1)
    #expect(history.convert(history.bounds, to: host.window) == resting.0)
    #expect(terminal.cell(at: terminal.convert(CGPoint(x: lifted.midX, y: lifted.midY), from: host.window))?.row == grid.rows - 1)

    _ = shell.write("\u{1b}[H\u{1b}[2J~/thrush % ".utf8)
    terminal.display(shell)
    #expect(terminal.transform == .identity && terminal.convert(terminal.cursorRect, to: host.window).minY < cursor.minY)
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
    #expect(terminal.historyOffset == 0)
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
@MainActor @Test func growingReplacementShellKeepsItsPromptBelowItsOwnHistory() throws {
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
    let held = terminal.convert(terminal.cursorRect, to: host.window)
    #expect(terminal.publishHeldGrid(for: host.canvas.viewportSize))
    let destination = try #require(terminal.gridSize)
    terminal.onHeldGridReady = { host.canvas.endHold() }
    shell.resize(to: destination)
    terminal.replaceDisplayedSnapshot(shell.snapshot(), receivedAt: nil)
    #expect(!terminal.holdsGridGeometry)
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
    #expect(terminal.historyOffset == 5)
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
@MainActor @Test func heldCanvasMovesToTheDestinationWithItsFirstResizedFrame() throws {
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
#endif
