import AppKit
import XCTest

/// Takes Thrush for Mac's theme gallery through design.md's Themes. The list opens from the View menu and from the
/// palette's Theme command on the theme in use, and the selection previews each theme on the open terminals. Return
/// keeps one, and Esc, ⇧⌘P and a click outside put back the one you had. A theme with only a dark appearance turns
/// the app dark while it's in use, which shows on a Mac in Light. The theme kept outlasts a relaunch. Opening Settings
/// ends a preview, and Settings' pop-up names the kept theme and chooses another. Its captures are the gallery over two
/// splits of colored output.
@MainActor final class ThemesTests: XCTestCase {
    private var app: XCUIApplication!
    private var step = 0

    func testTheGallery() throws {
        let env = ProcessInfo.processInfo.environment
        app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["THRUSH_APP"])))
        let server = try XCTUnwrap(env["THRUSH_SERVER"])
        // Each run starts on Thrush, whatever the last one kept.
        app.launchArguments = ["-server", server, "-theme", "Thrush"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 20), app.debugDescription)

        // The eight colors and their bright forms as blocks, then the six hues a row shows, as text.
        let colors = run(#"printf '\e]2;colors\a'; for i in 0 1 2 3 4 5 6 7; do printf '\e[4%dm      ' $i; done; "#
            + #"printf '\e[0m\n'; for i in 0 1 2 3 4 5 6 7; do printf '\e[10%dm      ' $i; done; printf '\e[0m\n'; "#
            + #"for c in 1:red 3:yellow 2:green 6:cyan 4:blue 5:magenta; do "#
            + #"printf '\e[3%sm%s \e[1;9%sm%s\e[0m  ' ${c%%:*} ${c#*:} ${c%%:*} ${c#*:}; done; echo; echo colors"#)
        app.typeKey("d", modifierFlags: .command)
        run("ls -lG /usr/bin | head -12; echo split", notIn: [colors])
        let light = lightness() > 0.5

        // The View menu opens the list on the theme in use, and the selection previews each theme it moves to.
        app.menuBars.menuBarItems["View"].click()
        app.menuBars.menuItems["Theme"].click()
        let gallery = field()
        XCTAssertEqual(selected()?.label, "Thrush", app.debugDescription)
        save("themes")
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertEqual(selected()?.label, "Catppuccin", app.debugDescription)
        save("themes-catppuccin")
        app.typeText("drac")
        XCTAssertEqual(selected()?.label, "Dracula", app.debugDescription)
        XCTAssertTrue(wait { self.lightness() < 0.3 }, "Dracula has only a dark appearance, so the app turns dark.")
        save("themes-dracula")

        // Esc puts back the theme you had.
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(gallery.waitForNonExistence(timeout: 10), "Esc should close the list.")
        XCTAssertTrue(wait { self.isThrush(light) }, "Esc should put back Thrush.")

        // The palette's Theme command opens it too, and Return keeps the theme.
        openFromPalette()
        XCTAssertEqual(selected()?.label, "Thrush", app.debugDescription)
        app.typeText("nord")
        XCTAssertEqual(selected()?.label, "Nord", app.debugDescription)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(gallery.waitForNonExistence(timeout: 10), "Return should close the list.")
        XCTAssertTrue(wait { self.lightness() < 0.3 }, "Nord should stay.")
        save("themes-nord")

        // The list starts on the kept theme, and ⇧⌘P and a click outside each put it back.
        openFromPalette()
        XCTAssertEqual(selected()?.label, "Nord", app.debugDescription)
        app.typeText("git")
        XCTAssertEqual(selected()?.label, "GitHub", app.debugDescription)
        if light { XCTAssertTrue(wait { self.lightness() > 0.6 }, "GitHub has a light appearance to preview.") }
        app.typeKey("p", modifierFlags: [.command, .shift])
        XCTAssertTrue(gallery.waitForNonExistence(timeout: 10), "⇧⌘P should close the list.")
        XCTAssertTrue(wait { self.lightness() < 0.3 }, "⇧⌘P should put back Nord.")
        openFromPalette()
        app.typeText("git")
        XCTAssertEqual(selected()?.label, "GitHub", app.debugDescription)
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.9)).click()
        XCTAssertTrue(gallery.waitForNonExistence(timeout: 10), "A click outside should close the list.")
        XCTAssertTrue(wait { self.lightness() < 0.3 }, "A click outside should put back Nord.")

        // Nord outlasts a relaunch. Opening Settings ends a preview, and Settings names Nord and chooses Thrush again.
        app.terminate()
        app.launchArguments = ["-server", server]
        app.launch()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(wait { self.lightness() < 0.3 }, "Nord should be kept.")
        app.menuBars.menuBarItems["View"].click()
        app.menuBars.menuItems["Theme"].click()
        XCTAssertEqual(selected()?.label, "Nord", app.debugDescription)
        app.typeText("drac")
        XCTAssertEqual(selected()?.label, "Dracula", app.debugDescription)
        app.typeKey(",", modifierFlags: .command)
        let names = ["Thrush", "Catppuccin", "GitHub", "Gruvbox", "One", "Rosé Pine", "Solarized", "Tokyo Night",
                     "Dracula", "Nord"]
        let picker = app.popUpButtons.matching(NSPredicate(format: "value IN %@", names)).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(picker.value as? String, "Nord")
        picker.click()
        save("themes-settings", screen: true)
        picker.menuItems["Thrush"].click()
        XCTAssertTrue(wait { picker.value as? String == "Thrush" }, app.debugDescription)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(wait { !picker.exists }, "⌘W should close Settings.")
        XCTAssertTrue(wait { self.isThrush(light) }, "Settings should choose Thrush, and Dracula's preview end.")
    }

    /// Runs the palette's Theme command.
    private func openFromPalette() {
        app.typeKey("p", modifierFlags: [.command, .shift])
        let placeholder = NSPredicate(format: "placeholderValue == %@", "Actions, tabs and folders")
        let palette = app.textFields.matching(placeholder).firstMatch
        XCTAssertTrue(palette.waitForExistence(timeout: 10), "⇧⌘P should open the palette. \(app.debugDescription)")
        app.typeText("theme")
        XCTAssertEqual(selected()?.label, "Theme", app.debugDescription)
        app.typeKey(.return, modifierFlags: [])
        field()
    }

    /// The list's field, which has the keyboard.
    @discardableResult
    private func field() -> XCUIElement {
        let field = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "Theme")).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "The list of themes should open. \(app.debugDescription)")
        return field
    }

    /// Whether the window shows Thrush in the Mac's appearance.
    private func isThrush(_ light: Bool) -> Bool { light ? lightness() > 0.6 : lightness() < 0.3 }

    /// The mean lightness, from 0 to 1, of the window's lower left, where the first split draws only its background.
    private func lightness() -> Double {
        let image = app.windows.firstMatch.screenshot().image
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return -1 }
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        var sum = 0.0, count = 0.0
        for y in stride(from: bitmap.pixelsHigh * 3 / 4, to: bitmap.pixelsHigh * 23 / 25, by: 4) {
            for x in stride(from: bitmap.pixelsWide * 3 / 100, to: bitmap.pixelsWide * 3 / 25, by: 4) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                sum += 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
                count += 1
            }
        }
        return count > 0 ? sum / count : -1
    }

    /// The palette's selected row.
    private func selected() -> XCUIElement? {
        let rows = app.buttons.matching(NSPredicate(format: "isSelected == true"))
        _ = wait(timeout: 5) { rows.firstMatch.exists }
        return rows.firstMatch.exists ? rows.firstMatch : nil
    }

    /// Types a command and waits for its output in a terminal, returning the marker that finds that terminal again.
    /// Without a terminal to type in, it waits for one that isn't one of the others to take the keyboard.
    @discardableResult
    private func run(_ command: String, notIn others: [String] = []) -> String {
        step += 1
        let output = "\(command.split(separator: " ").last!)-\(step)"
        let focused = app.textViews.matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch
        XCTAssertTrue(wait(timeout: 10) {
            let value = focused.value as? String ?? ""
            return focused.exists && others.allSatisfy { !value.contains($0) }
        }, "The terminal should have the keyboard. \(app.debugDescription)")
        app.typeText("\(command)-\(step)\n")
        let found = wait(timeout: 20) {
            self.app.textViews.allElementsBoundByIndex.contains {
                let value = $0.value as? String ?? ""
                return value.components(separatedBy: output).count > 2 && others.allSatisfy { !value.contains($0) }
            }
        }
        XCTAssertTrue(found, "\(command) should run. \(app.debugDescription)")
        return output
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
        attachment.name = "thrush-e2e__app-\(name)__"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
