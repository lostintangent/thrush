import AppKit
import XCTest

/// Fills the test's server, which runs 16 shells, with a tab for each, so the next tab's terminal waits for a free one
/// and says why. A shell that exits makes room, and the waiting terminal starts by itself.
final class FullServerTests: AppTestCase {

    func testATerminalWaitsForAFreeOneWhenTheServerIsFull() throws {
        try launch()
        defer { app.terminate() }
        let first = run("echo first")
        for _ in 1..<16 {
            app.typeKey("t", modifierFlags: .command)
            run("echo tab")
        }

        // The 17th asks a full server, so it waits on the canvas with the reason.
        app.typeKey("t", modifierFlags: .command)
        let notice = app.staticTexts["Waiting for a free terminal"]
        XCTAssertTrue(notice.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Thrush is running as many terminals as it can. Close one, and this one starts."]
            .exists, app.debugDescription)
        save("full")

        // The first tab's shell exits, and the waiting terminal starts in the room it leaves.
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(wait { self.terminal(first) != nil }, app.debugDescription)
        app.typeText("exit\n")
        XCTAssertTrue(wait { self.terminal(first) == nil }, "The first tab should close as its shell exits.")
        app.typeKey("9", modifierFlags: .command)
        XCTAssertTrue(notice.waitForNonExistence(timeout: 20), "The waiting terminal should start by itself.")
        run("echo started")
        save("started")
    }
}
