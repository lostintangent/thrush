import AppKit
import XCTest

/// Takes Thrush for Mac's favorites and recents through the location field, a tab's menu, New Tab's menu and Clear
/// Recents, and a local address a terminal prints through the strip's button and the field.
@MainActor final class LocationTests: XCTestCase {
    private var app: XCUIApplication!

    func testFavoritesAndRecents() throws {
        let env = ProcessInfo.processInfo.environment
        app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["THRUSH_APP"])))
        app.launchArguments = ["-server", try XCTUnwrap(env["THRUSH_SERVER"])]
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        // The test server's shells have a home of their own, so the folder is named from the root.
        app.typeText("mkdir -p project/alpha project/beta; echo \"folder=$(pwd -P)/project.\"\n")
        var folder = ""
        XCTAssertTrue(wait(timeout: 20) {
            let text = self.app.textViews.firstMatch.value as? String ?? ""
            guard let match = text.firstMatch(of: /folder=(\/\S+)\./) else { return false }
            // The app shows a path in /private/var as the system names it, from /var.
            folder = String(match.1).replacing(/^\/private\/var\//, with: "/var/")
            return true
        }, app.debugDescription)
        let folderTabs = window.staticTexts.matching(NSPredicate(format: "value == %@", "project"))

        // Opening a folder and a page from the field makes them recents, the latest first.
        open(folder)
        XCTAssertTrue(folderTabs.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        open("localhost:8999")
        XCTAssertTrue(window.staticTexts["Waiting for localhost:8999"].waitForExistence(timeout: 20), app.debugDescription)
        let newTab = window.menuButtons["New Tab"]
        newTab.rightClick()
        XCTAssertNotNil(shown("localhost:8999"), "New Tab's menu should list a page opened last. \(app.debugDescription)")
        XCTAssertNotNil(shown(folder), "New Tab's menu should list a folder opened last.")
        save("new-tab-menu", screen: true)
        app.typeKey(.escape, modifierFlags: [])

        // A tab's menu keeps its folder as a favorite, and New Tab's menu opens it.
        let folderTab = folderTabs.firstMatch
        folderTab.rightClick()
        try XCTUnwrap(shown("Add to Favorites"), app.debugDescription).click()
        folderTab.rightClick()
        XCTAssertNotNil(shown("Remove from Favorites"), "A favorite's tab should offer to let it go.")
        app.typeKey(.escape, modifierFlags: [])

        // Clear Recents forgets the page and keeps the favorite.
        app.menuBars.menuBarItems["File"].click()
        try XCTUnwrap(shown("Clear Recents"), app.debugDescription).click()
        newTab.rightClick()
        XCTAssertNotNil(shown(folder), "Clearing recents should keep the favorites.")
        XCTAssertNil(shown("localhost:8999", timeout: 2), "Clearing recents should forget the page.")
        save("cleared", screen: true)
        try XCTUnwrap(shown(folder)).click()
        XCTAssertTrue(wait { folderTabs.count == 2 },
                      "A favorite in New Tab's menu should open a terminal there. \(app.debugDescription)")

        // With nothing typed the field lists the favorites and the recents.
        app.typeKey("l", modifierFlags: .command)
        let field = window.textFields.firstMatch
        XCTAssertTrue(window.staticTexts[folder].waitForExistence(timeout: 10), "The field should list its favorites.")
        save("list")
        // A path completes to the folders in it, inline, and Return opens the completed folder.
        app.typeText(folder + "/a")
        XCTAssertEqual(field.value as? String, folder + "/alpha", "A path should complete to the folder it starts.")
        XCTAssertTrue(window.staticTexts[folder + "/alpha"].exists, "The list should show the folder it completes to.")
        save("completed")
        app.typeText("\n")
        let alpha = window.staticTexts.matching(NSPredicate(format: "value == %@", "alpha"))
        XCTAssertTrue(alpha.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        // A recent page completes too.
        open("localhost:8999")
        app.typeKey("l", modifierFlags: .command)
        app.typeText("loc")
        XCTAssertEqual(field.value as? String, "localhost:8999", "Typing should complete to a recent page.")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), app.debugDescription)

        // Down moves through the list, the field shows the selected row, and its star keeps it as a favorite while
        // the field stays open.
        app.typeKey("l", modifierFlags: .command)
        XCTAssertTrue(window.staticTexts["localhost:8999"].waitForExistence(timeout: 10), app.debugDescription)
        var row = 0
        while field.value as? String != "localhost:8999", row < 4 {
            app.typeKey(.downArrow, modifierFlags: [])
            row += 1
        }
        XCTAssertEqual(field.value as? String, "localhost:8999", "Down should move to the page's row.")
        let page = window.staticTexts["localhost:8999"]
        let star = try XCTUnwrap(window.buttons.matching(NSPredicate(format: "label == %@", "Add to Favorites"))
            .allElementsBoundByIndex.first { abs($0.frame.midY - page.frame.midY) < 6 }, app.debugDescription)
        star.click()
        XCTAssertTrue(wait { window.buttons.matching(NSPredicate(format: "label == %@", "Remove from Favorites")).count == 2 },
                      "The star should keep the page as a favorite. \(app.debugDescription)")
        XCTAssertTrue(field.exists, "The field should stay open after a star.")
        save("starred")
        // A click on a row opens it, even where the list hangs over a split that isn't focused.
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), app.debugDescription)
        app.typeKey("d", modifierFlags: .command)
        app.typeKey(.leftArrow, modifierFlags: [.command, .option])
        app.typeKey("l", modifierFlags: .command)
        XCTAssertTrue(window.staticTexts[folder + "/alpha"].waitForExistence(timeout: 10), app.debugDescription)
        save("over-split")
        window.staticTexts[folder + "/alpha"].click()
        XCTAssertTrue(wait { alpha.count == 2 }, "A click on a row should open it. \(app.debugDescription)")
    }

    func testALocalAddress() throws {
        let env = ProcessInfo.processInfo.environment
        app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["THRUSH_APP"])))
        app.launchArguments = ["-server", try XCTUnwrap(env["THRUSH_SERVER"])]
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        // The terminal serves a page on a free port, in the foreground so Control-C stops it, with http.server skipping
        // the name lookup it makes as it binds, which can raise macOS's local network prompt.
        app.typeText("port=$(python3 -c 'import socket; s = socket.socket(); s.bind((\"127.0.0.1\", 0)); " +
                     "print(s.getsockname()[1])'); site=$(mktemp -d); " +
                     "echo '<title>Local page</title><h1>Local page</h1>' > $site/index.html; echo \"port=$port.\"; " +
                     "python3 -c 'import runpy, socket; socket.getfqdn = lambda name: name; " +
                     "runpy.run_module(\"http.server\", run_name=\"__main__\")' $port --bind 127.0.0.1 --directory $site 2> /dev/null\n")
        var port = ""
        XCTAssertTrue(wait(timeout: 20) {
            let text = self.app.textViews.firstMatch.value as? String ?? ""
            port = text.firstMatch(of: /port=(\d+)\./).map { String($0.1) } ?? ""
            return !port.isEmpty
        }, "The shell should print a free port. \(app.debugDescription)")
        let address = "127.0.0.1:\(port)"
        let button = window.buttons[address]

        // The strip offers the address a server prints once it answers, and the field lists it.
        XCTAssertTrue(button.waitForExistence(timeout: 30), "The strip should offer the address. \(app.debugDescription)")
        save("offered")
        app.typeKey("l", modifierFlags: .command)
        let field = window.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        app.typeText("127.0")
        XCTAssertEqual(field.value as? String, address, "Typing should complete to the printed address.")
        save("listed")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), app.debugDescription)

        // An Option-click opens it in a split beside the terminal, and the button leaves while the page is open.
        let heading = app.webViews.staticTexts["Local page"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), app.debugDescription)
        XCUIElement.perform(withKeyModifiers: .option) { button.click() }
        XCTAssertTrue(heading.waitForExistence(timeout: 30), "An Option-click should open the page. \(app.debugDescription)")
        XCTAssertTrue(terminalShows, "The page should open in a split beside the terminal.")
        XCTAssertTrue(button.waitForNonExistence(timeout: 10), "The button should leave once the page is open.")
        save("split")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(button.waitForExistence(timeout: 10), "Closing the page should offer the address again.")

        // A click opens it in a tab, and the terminal's tab doesn't offer it while that tab is open.
        button.click()
        XCTAssertTrue(heading.waitForExistence(timeout: 30), "A click should open the page. \(app.debugDescription)")
        XCTAssertFalse(terminalShows, "A click should open the page in a tab of its own.")
        app.typeKey("[", modifierFlags: [.command, .shift])
        XCTAssertTrue(wait { self.terminalShows }, app.debugDescription)
        XCTAssertFalse(button.waitForExistence(timeout: 4), "A page open in another tab shouldn't be offered.")
        save("open-elsewhere")
        app.typeKey("]", modifierFlags: [.command, .shift])
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(button.waitForExistence(timeout: 10), "Closing the page's tab should offer the address again.")

        // Stopping the server takes the button away.
        app.typeKey("c", modifierFlags: .control)
        XCTAssertTrue(button.waitForNonExistence(timeout: 10), "The button should leave once the server stops.")
        save("stopped")
    }

    private var terminalShows: Bool {
        let terminal = app.textViews.firstMatch
        return terminal.exists && terminal.isHittable
    }

    /// Opens a page or folder from ⌘L's field.
    private func open(_ entry: String) {
        app.typeKey("l", modifierFlags: .command)
        let field = app.windows.firstMatch.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        app.typeKey("a", modifierFlags: .command)
        app.typeText(entry + "\n")
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), app.debugDescription)
    }

    /// A menu item on screen, rather than its namesake in the menu bar.
    private func shown(_ title: String, timeout: TimeInterval = 10) -> XCUIElement? {
        let items = app.menuItems.matching(NSPredicate(format: "title == %@", title))
        _ = wait(timeout: timeout) { items.allElementsBoundByIndex.contains { $0.isHittable } }
        return items.allElementsBoundByIndex.first { $0.isHittable }
    }

    private func wait(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return condition()
    }

    private func save(_ name: String, screen: Bool = false) {
        Thread.sleep(forTimeInterval: 0.4)
        let shot = screen ? XCUIScreen.main.screenshot() : app.windows.firstMatch.screenshot()
        let attachment = XCTAttachment(data: shot.pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = "thrush-e2e__app-location-\(name)__"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
