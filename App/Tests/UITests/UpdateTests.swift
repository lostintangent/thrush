import AppKit
import XCTest

/// Updates Thrush for Mac from a feed the runner serves, whose latest release is this app a version later, both signed
/// by one throwaway identity. The update downloads in the background, the Thrush menu offers Restart to Update, and the
/// app quits, takes the new version's place and opens again, with its terminal still running on the server the older
/// app left. Then Check for Updates says it's up to date. The app runs its own server here, as it does for a person,
/// rather than the runner's.
@MainActor final class UpdateTests: XCTestCase {
    private var app: XCUIApplication!

    func testRestartToUpdateKeepsTheTerminalRunning() throws {
        let env = ProcessInfo.processInfo.environment
        let bundle = URL(fileURLWithPath: try XCTUnwrap(env["THRUSH_APP"]))
        let version = try XCTUnwrap(env["THRUSH_UPDATE"])
        let info = bundle.appending(path: "Contents/Info.plist")
        let identifier = try XCTUnwrap(NSDictionary(contentsOf: info)?["CFBundleIdentifier"] as? String)
        app = XCUIApplication(url: bundle)
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 30), app.debugDescription)
        let shell = try process(after: "before")

        // The update downloads in the background, and the Thrush menu offers it.
        XCTAssertTrue(menu(offers: "Restart to Update", timeout: 90), "The update should be ready. \(app.debugDescription)")
        save("ready")
        let before = Set(NSRunningApplication.runningApplications(withBundleIdentifier: identifier).map(\.processIdentifier))
        app.menuItems["Restart to Update"].click()

        // The app quits, takes the new version's place and opens again on its own.
        XCTAssertTrue(wait(timeout: 60) {
            NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
                .contains { !before.contains($0.processIdentifier) && !$0.isTerminated }
        }, "The new version should open once the old one quits.")
        XCTAssertEqual(NSDictionary(contentsOf: info)?["CFBundleShortVersionString"] as? String, version,
                       "The new version should be in the app's place.")
        app.activate()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertEqual(try process(after: "after"), shell,
                       "The terminal should keep running on the server the older app left.")
        save("updated")

        // The new version is the latest, and Check for Updates says so.
        XCTAssertTrue(menu(offers: "Check for Updates…", timeout: 10), app.debugDescription)
        app.menuItems["Check for Updates…"].click()
        XCTAssertTrue(app.staticTexts["Thrush is up to date"].waitForExistence(timeout: 20), app.debugDescription)
        save("up-to-date")
        app.buttons["OK"].firstMatch.click()
    }

    /// The terminal's shell, from the number it prints after `label`. The typed line has `$$` there, so it never
    /// matches.
    private func process(after label: String) throws -> String {
        app.typeText("echo \(label)=$$.\n")
        var shell = ""
        XCTAssertTrue(wait(timeout: 20) {
            let text = self.app.textViews.firstMatch.value as? String ?? ""
            guard let start = text.range(of: "\(label)=", options: .backwards)?.upperBound else { return false }
            shell = String(text[start...].prefix(while: \.isNumber))
            return !shell.isEmpty
        }, app.debugDescription)
        return try XCTUnwrap(shell.isEmpty ? nil : shell)
    }

    /// Opens the Thrush menu until it offers `title`, and leaves it open.
    private func menu(offers title: String, timeout: TimeInterval) -> Bool {
        wait(timeout: timeout) {
            self.app.menuBars.menuBarItems["Thrush"].click()
            if self.app.menuItems[title].waitForExistence(timeout: 2) { return true }
            self.app.typeKey(.escape, modifierFlags: [])
            Thread.sleep(forTimeInterval: 2)
            return false
        }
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
        let attachment = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation,
                                       uniformTypeIdentifier: "public.png")
        attachment.name = "thrush-e2e__app-update-\(name)__"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
