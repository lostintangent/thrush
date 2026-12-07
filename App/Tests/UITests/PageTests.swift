import AppKit
import XCTest

/// Takes a web tab through a local server that isn't up yet, the page it serves once a terminal starts it, finding in
/// that page, and an address that fails with its reason and Try Again.
@MainActor final class PageTests: XCTestCase {
    private var app: XCUIApplication!
    /// The late page's favicon, a small orange square.
    private static let icon = "iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR4nGN4FqBBEmIY1TCqYfhqAADQeF4Q06foawAAAABJRU5ErkJggg=="

    func testWaitingFindingAndFailing() throws {
        let env = ProcessInfo.processInfo.environment
        app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["THRUSH_APP"])))
        app.launchArguments = ["-server", try XCTUnwrap(env["THRUSH_SERVER"])]
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 20), app.debugDescription)

        // A local address waits for its server, here a dev server the terminal starts once the page's tab is open,
        // and loads once the server answers.
        app.typeText("port=$(python3 -c 'import socket; s = socket.socket(); s.bind((\"127.0.0.1\", 0)); " +
                     "print(s.getsockname()[1])'); site=$(mktemp -d); " +
                     "echo '<title>Late page</title><link rel=icon href=icon.png><h1>Late page</h1>" +
                     "<p>A word to find: findable.</p>' > $site/index.html; echo \(Self.icon) | base64 -d > $site/icon.png; " +
                     "echo \"port=$port.\"\n")
        var port = ""
        XCTAssertTrue(wait(timeout: 20) {
            let text = self.app.textViews.firstMatch.value as? String ?? ""
            port = text.firstMatch(of: /port=(\d+)\./).map { String($0.1) } ?? ""
            return !port.isEmpty
        }, "The shell should print a free port. \(app.debugDescription)")
        open("http://127.0.0.1:\(port)/")
        let waiting = app.staticTexts["Waiting for 127.0.0.1:\(port)"]
        XCTAssertTrue(waiting.waitForExistence(timeout: 20), app.debugDescription)
        save("waiting")
        app.typeKey("1", modifierFlags: .command)
        app.typeText("python3 -m http.server $port --bind 127.0.0.1 --directory $site 2> /dev/null &\n")
        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["Late page"].waitForExistence(timeout: 30), "The page should load once its server answers.")
        XCTAssertFalse(waiting.exists, "Waiting should end once the page loads.")
        let heading = app.webViews.staticTexts["Late page"].firstMatch
        XCTAssertGreaterThanOrEqual(heading.frame.minY, window.frame.minY + 52, "A page should start below the strip.")
        save("loaded")

        // ⌘F finds in the page with the system's find bar.
        app.typeKey("f", modifierFlags: .command)
        let find = window.searchFields.firstMatch
        XCTAssertTrue(find.waitForExistence(timeout: 10), "⌘F should show a find bar over the page. \(app.debugDescription)")
        app.typeText("findable")
        save("find")
        app.typeKey(.escape, modifierFlags: [])


        // Any other failure says why, with Try Again.
        open("https://thrush-e2e.invalid/")
        let tryAgain = window.buttons["Try Again"]
        XCTAssertTrue(tryAgain.waitForExistence(timeout: 30), app.debugDescription)
        save("failed")
    }

    /// Opens an address with ⌘L, in the selected tab when it holds a page or in a new tab beside it.
    private func open(_ address: String) {
        app.typeKey("l", modifierFlags: .command)
        let field = app.windows.firstMatch.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        app.typeKey("a", modifierFlags: .command)
        app.typeText(address + "\n")
    }

    private func wait(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return condition()
    }

    private func save(_ name: String) {
        Thread.sleep(forTimeInterval: 0.4)
        let attachment = XCTAttachment(data: app.windows.firstMatch.screenshot().pngRepresentation,
                                       uniformTypeIdentifier: "public.png")
        attachment.name = "thrush-e2e__app-page-\(name)__"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
