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
                     "<p>A word to find: findable.</p><script>const kept = document.cookie.includes(\"thrush=kept\"); " +
                     "document.cookie = \"thrush=kept; max-age=86400\"; " +
                     "document.write(kept ? \"Signed in\" : \"New visitor\")</script>' > $site/index.html; " +
                     "echo \(Self.icon) | base64 -d > $site/icon.png; " +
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
        // http.server without the name lookup it makes as it binds, which can raise macOS's local network prompt.
        app.typeText("python3 -c 'import runpy, socket; socket.getfqdn = lambda name: name; " +
                     "runpy.run_module(\"http.server\", run_name=\"__main__\")' $port --bind 127.0.0.1 --directory $site 2> /dev/null &\n")
        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["Late page"].waitForExistence(timeout: 30), "The page should load once its server answers.")
        XCTAssertFalse(waiting.exists, "Waiting should end once the page loads.")
        let heading = app.webViews.staticTexts["Late page"].firstMatch
        XCTAssertGreaterThanOrEqual(heading.frame.minY, window.frame.minY + 52, "A page should start below the strip.")
        save("loaded")
        // The page's controls come in as the pointer reaches the strip.
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0)).withOffset(CGVector(dx: 0, dy: 26)).hover()
        save("controls")

        // ⌘F finds in the page with the system's find bar.
        app.typeKey("f", modifierFlags: .command)
        let find = window.searchFields.firstMatch
        XCTAssertTrue(find.waitForExistence(timeout: 10), "⌘F should show a find bar over the page. \(app.debugDescription)")
        app.typeText("findable")
        XCTAssertFalse(window.checkBoxes["Replace"].exists, "A page's find bar has nothing to replace.")
        save("find")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(find.waitForNonExistence(timeout: 10), "Esc should close the find bar.")
        XCTAssertTrue(app.staticTexts["New visitor"].exists, "The page should set its cookie on the first visit.")


        // Any other failure says why, with Try Again.
        open("https://thrush-e2e.invalid/")
        let tryAgain = window.buttons["Try Again"]
        XCTAssertTrue(tryAgain.waitForExistence(timeout: 30), app.debugDescription)
        save("failed")

        // Sign-ins last: after a quit, the page's cookie is still there.
        Thread.sleep(forTimeInterval: 2)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        open("http://127.0.0.1:\(port)/")
        XCTAssertTrue(app.staticTexts["Signed in"].waitForExistence(timeout: 30),
                      "A page's cookie should last across a quit. \(app.debugDescription)")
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
