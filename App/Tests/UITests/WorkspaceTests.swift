import AppKit
import XCTest

/// Takes Thrush for Mac through its tabs, splits and web tabs with real keys and clicks, then quits and opens it
/// again to see the same terminals come back.
final class WorkspaceTests: AppTestCase {

    func testTabsSplitsAndPages() throws {
        try launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        var first = run("echo one")
        save("launch")

        // ⌘D splits right and ⇧⌘D splits down, each giving its new terminal the keyboard.
        app.typeKey("d", modifierFlags: .command)
        let second = run("echo two", notIn: [first])
        app.typeKey("d", modifierFlags: [.command, .shift])
        let third = run("echo three", notIn: [first, second])
        XCTAssertEqual(visibleTerminals().count, 3)
        save("splits")

        // At rest no split shows its handle, and the pointer near a split's top shows that one's.
        let rest = frame(of: second)
        point(x: rest.midX, y: rest.midY).hover()
        Thread.sleep(forTimeInterval: 1.5)
        save("handles-rest")
        save("divider-rest")
        point(x: rest.midX + 80, y: rest.minY + 20).hover()
        Thread.sleep(forTimeInterval: 0.4)
        save("handles-hover")
        point(x: rest.midX, y: rest.midY).hover()

        // Only the strip's empty row moves the window. A drag from a split's handle or its terminal's top row, both
        // under the toolbar's band, stays in the split, and a double-click on the strip zooms the window and a second
        // puts it back.
        let before = window.frame, canvas = self.frame(of: second)
        for start in [point(x: canvas.midX, y: canvas.minY + 5), point(x: canvas.minX + 40, y: canvas.minY + 12)] {
            start.click(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 60, dy: 40)), withVelocity: .slow,
                        thenHoldForDuration: 0.1)
            XCTAssertEqual(window.frame, before, "A drag in a split shouldn't move the window.")
        }
        let strip = point(x: (window.menuButtons["New Tab"].frame.maxX + before.maxX) / 2, y: before.minY + 26)
        strip.click(forDuration: 0.2, thenDragTo: strip.withOffset(CGVector(dx: 60, dy: 40)), withVelocity: .slow,
                    thenHoldForDuration: 0.1)
        XCTAssertTrue(wait { self.near(window.frame, before.offsetBy(dx: 60, dy: 40)) },
                      "A drag on the strip should move the window. \(window.frame) from \(before)")
        let moved = window.frame
        point(x: (window.menuButtons["New Tab"].frame.maxX + moved.maxX) / 2, y: moved.minY + 26).doubleClick()
        XCTAssertTrue(wait { window.frame.width > moved.width }, "A double-click on the strip should zoom the window.")
        save("zoomed")
        let zoomed = window.frame
        point(x: (window.menuButtons["New Tab"].frame.maxX + zoomed.maxX) / 2, y: zoomed.minY + 26).doubleClick()
        XCTAssertTrue(wait { self.near(window.frame, moved) }, "A second double-click should put the window back.")

        // ⌥⌘← moves the keyboard to the split on the left, whose handle shows a moment in the tab's tint.
        Thread.sleep(forTimeInterval: 1.5)
        app.typeKey(.leftArrow, modifierFlags: [.command, .option])
        save("handles-focus")
        first = run("echo left", in: first)

        // Dragging the divider moves it with the pointer, and a double-click evens it. Both hold the divider a quarter
        // of the way down, clear of where the right column's divider meets it.
        let left = frame(of: first)
        let edge = divider(after: left)
        // Within its reach a divider lights, and where dividers meet they all do.
        edge.hover()
        Thread.sleep(forTimeInterval: 0.4)
        save("divider-hover")
        edge.click(forDuration: 0.2, thenDragTo: edge.withOffset(CGVector(dx: 120, dy: 0)), withVelocity: .slow,
                   thenHoldForDuration: 0.1)
        XCTAssertEqual(frame(of: first).width, left.width + 120, accuracy: 2, "The divider should follow the pointer.")
        save("dragged")
        divider(after: frame(of: first)).doubleClick()
        XCTAssertTrue(wait { abs(self.frame(of: first).width - self.frame(of: second).width) <= 2 },
                      "A double-click should even the divider.")

        // Where the right column's divider meets the middle one, a drag moves both and a double-click evens both.
        let width = frame(of: first).width, row = rowY(between: second, and: third)
        let corner = point(x: frame(of: first).maxX + 0.5, y: row)
        corner.hover()
        Thread.sleep(forTimeInterval: 0.4)
        save("divider-junction")
        corner.click(forDuration: 0.2, thenDragTo: corner.withOffset(CGVector(dx: -80, dy: 60)), withVelocity: .slow,
                     thenHoldForDuration: 0.1)
        XCTAssertEqual(frame(of: first).width, width - 80, accuracy: 2, "The corner should move the column.")
        XCTAssertEqual(rowY(between: second, and: third), row + 60, accuracy: 2, "The corner should move the row.")
        save("corner")
        point(x: frame(of: first).maxX + 0.5, y: rowY(between: second, and: third)).doubleClick()
        XCTAssertTrue(wait {
            abs(self.frame(of: first).width - self.frame(of: second).width) <= 2
                && abs(self.rowY(between: second, and: third) - row) <= 2
        }, "A double-click where dividers meet should even both.")

        // Dropping a split by its handle on another's edge moves it there with the keyboard, and leaves the window
        // where it is, and a drop in the middle of a canvas puts it back.
        let target = frame(of: third), placed = window.frame
        handle(of: first).click(forDuration: 0.2, thenDragTo: point(x: target.maxX - target.width / 10, y: target.midY),
                                withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(wait {
            let moved = self.frame(of: first), beside = self.frame(of: third)
            return moved.minX >= beside.maxX && moved.minY >= self.frame(of: second).maxY
                && abs(moved.width - beside.width) <= 2
        }, "The split should take the trailing half of the one it was dropped on.")
        XCTAssertEqual(window.frame, placed, "Moving a split shouldn't move the window.")
        save("moved")
        first = run("echo moved", in: first)
        let arranged = [first, second, third].map { frame(of: $0) }
        let middle = frame(of: second)
        handle(of: first).click(forDuration: 0.2, thenDragTo: point(x: middle.midX, y: middle.midY),
                                withVelocity: .slow, thenHoldForDuration: 0.3)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual([first, second, third].map { frame(of: $0) }, arranged,
                       "A drop in the middle of a canvas should change nothing.")

        // ⌘T opens a tab with its own terminal, and ⌘1 comes back to the first with its keyboard where it was.
        app.typeKey("t", modifierFlags: .command)
        let tab = run("echo tab", notIn: [first, second, third])
        XCTAssertEqual(visibleTerminals().count, 1, "Only the selected tab's splits should show.")
        save("tab")
        app.typeKey("1", modifierFlags: .command)
        first = run("echo back", in: first)

        // ⌘W closes the focused split, and ⇧⌘T brings back the same terminal.
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(wait { self.visibleTerminals().count == 2 }, "⌘W should close the focused split.")
        save("closed")
        app.typeKey("t", modifierFlags: [.command, .shift])
        XCTAssertTrue(wait { self.visibleTerminals().count == 3 }, "⇧⌘T should reopen the split.")
        first = run("echo again", in: first)
        save("reopened")

        // A ⌘-click on a local link opens it in a web tab beside the terminal's tab.
        let page = try XCTUnwrap(ProcessInfo.processInfo.environment["THRUSH_PAGE"])
        app.typeText("printf '\\e]8;;\(page)\\e\\\\Local page\\e]8;;\\e\\\\\\n'\n")
        let link = app.links["Local page"]
        XCTAssertTrue(link.waitForExistence(timeout: 10), app.debugDescription)
        XCUIElement.perform(withKeyModifiers: .command) {
            link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        }
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10), "A ⌘-click should open a web tab.")
        XCTAssertTrue(app.staticTexts["Thrush page"].waitForExistence(timeout: 10), app.debugDescription)
        save("page")
        // Quitting and opening again restores the windows, tabs and splits, attached to the same terminals.
        app.terminate()
        app.launch()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 20), "The web tab should come back selected.")
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(wait(timeout: 20) { self.visibleTerminals().count == 3 }, app.debugDescription)
        for marker in [first, second, third] {
            XCTAssertTrue(wait(timeout: 20) { self.terminal(marker) != nil },
                          "The terminal that printed \(marker) should come back.")
        }
        save("restored")
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(wait(timeout: 20) { self.terminal(tab) != nil }, "The other tab's terminal should come back.")
        save("restored-tab")

        // In full screen the strip keeps the top of the screen with nothing over it, and the grid stays under it, even
        // as the menu bar comes down.
        app.windows.firstMatch.buttons["_XCUI:FullScreenWindow"].click()
        XCTAssertTrue(wait { self.app.windows.firstMatch.frame.minY == 0 }, "The window should fill the screen.")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(frame(of: tab).minY, 52, accuracy: 1, "The grid should start under the strip.")
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).hover()
        Thread.sleep(forTimeInterval: 1.5)
        save("full-screen-menu", of: XCUIScreen.main)
        XCTAssertEqual(frame(of: tab).minY, 52, accuracy: 1, "The menu bar shouldn't move the grid.")
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).hover()
        Thread.sleep(forTimeInterval: 1.5)
        let newTab = app.windows.firstMatch.menuButtons["New Tab"]
        XCTAssertTrue(newTab.isHittable, "New Tab should take clicks in full screen. \(app.debugDescription)")
        newTab.click()
        run("echo full", notIn: [first, second, third, tab])
        save("full-screen", of: XCUIScreen.main)
    }

    /// Where the terminal that printed a marker sits, or nowhere once it's gone.
    private func frame(of marker: String) -> CGRect { terminal(marker)?.frame ?? .zero }

    /// A point on the divider at a split's trailing edge, a quarter of the way down it.
    private func divider(after split: CGRect) -> XCUICoordinate {
        point(x: split.maxX + 0.5, y: split.minY + split.height / 4)
    }

    /// The middle of the row divider between the terminal above and the one below.
    private func rowY(between above: String, and below: String) -> CGFloat {
        (frame(of: above).maxY + frame(of: below).minY) / 2
    }

    /// The handle at the top of a terminal's split.
    private func handle(of marker: String) -> XCUICoordinate {
        let frame = self.frame(of: marker)
        return point(x: frame.midX, y: frame.minY + 5)
    }

    private func point(x: CGFloat, y: CGFloat) -> XCUICoordinate {
        let window = app.windows.firstMatch
        return window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: x - window.frame.minX, dy: y - window.frame.minY))
    }

    private func near(_ frame: CGRect, _ other: CGRect) -> Bool {
        [frame.minX - other.minX, frame.minY - other.minY, frame.width - other.width, frame.height - other.height]
            .allSatisfy { abs($0) <= 2 }
    }
}
