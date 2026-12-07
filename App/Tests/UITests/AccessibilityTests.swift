import AppKit
import XCTest

/// Audits each surface of Thrush for Mac's chrome with XCTest's accessibility audit, which finds what VoiceOver and
/// Full Keyboard Access can't reach or name and text without the contrast to read: the strip and its tabs, a web tab's
/// capsule and New Tab, the location field, the palette, splits and their dividers, the close sheet, notices, the quick
/// terminal, find, Settings and the updater. Each test opens one surface as a person would and audits it.
final class AccessibilityTests: AppTestCase {

    func testStrip() throws {
        try launchFresh()
        defer { app.terminate() }
        let first = run("echo one")
        app.typeKey("t", modifierFlags: .command)
        let second = run("printf '\\e]2;server\\a'; echo two", notIn: [first])
        app.typeKey("t", modifierFlags: .command)
        run("printf '\\a'; echo three", notIn: [first, second])
        app.typeKey("1", modifierFlags: .command)
        // Each tab is a tab button that says whether it's selected and has a close button, and a click where it says
        // it is selects it.
        let window = app.windows.firstMatch
        XCTAssertEqual(window.tabGroups["Tabs"].tabs.count, 3, app.debugDescription)
        let server = tabs("server", in: window).firstMatch
        XCTAssertFalse(server.isSelected, app.debugDescription)
        XCTAssertTrue(server.buttons["Close Tab"].exists, app.debugDescription)
        server.click()
        XCTAssertTrue(wait { server.isSelected }, "A click on a tab's frame should select it. \(app.debugDescription)")
        audit("strip")
    }

    func testWebCapsuleAndNewTab() throws {
        try launchFresh()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        open(try XCTUnwrap(ProcessInfo.processInfo.environment["THRUSH_PAGE"]))
        XCTAssertTrue(app.webViews.staticTexts["Thrush page"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        // The pointer leaves the strip, and the capsule fades out.
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).hover()
        Thread.sleep(forTimeInterval: 1.5)
        // Out of sight, the capsule's controls stay where VoiceOver and Full Keyboard Access find them.
        for name in ["Back", "Forward", "Address", "Reload"] {
            XCTAssertTrue(window.buttons[name].exists, "\(name) left the accessibility tree with the capsule hidden")
        }
        audit("capsule-hidden")
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0)).withOffset(CGVector(dx: 0, dy: 26)).hover()
        Thread.sleep(forTimeInterval: 1)
        audit("capsule-shown")
    }

    func testLocationField() throws {
        try launchFresh()
        defer { app.terminate() }
        open("/tmp")
        run("echo folder")
        app.typeKey("l", modifierFlags: .command)
        XCTAssertTrue(app.windows.firstMatch.textFields.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        app.typeText("/")
        audit("location")
        app.typeKey(.escape, modifierFlags: [])
    }

    func testPalette() throws {
        try launchFresh()
        defer { app.terminate() }
        let first = run("echo one")
        app.typeKey("t", modifierFlags: .command)
        run("echo two", notIn: [first])
        app.typeKey("p", modifierFlags: [.command, .shift])
        let field = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "Actions, tabs and folders"))
            .firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        audit("palette")
        app.typeText("sp")
        audit("palette-typed")
        app.typeKey(.escape, modifierFlags: [])
    }

    func testSplits() throws {
        try launchFresh()
        defer { app.terminate() }
        let first = run("echo one")
        app.typeKey("d", modifierFlags: .command)
        let second = run("echo two", notIn: [first])
        app.typeKey("d", modifierFlags: [.command, .shift])
        run("echo three", notIn: [first, second])
        audit("splits")
        // The divider over the focused split reads the rows on each side, and ⌃⌘↑ gives that split one row more.
        let divider = app.windows.firstMatch.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ AND value CONTAINS %@", "Divider", "rows below")).firstMatch
        XCTAssertTrue(divider.waitForExistence(timeout: 10), app.debugDescription)
        func rowsBelow() -> Int? {
            (divider.value as? String)?.split(separator: ", ").last?.split(separator: " ").first.flatMap { Int($0) }
        }
        let rows = try XCTUnwrap(rowsBelow(), "\(divider.value ?? "no value")")
        app.typeKey(.upArrow, modifierFlags: [.command, .control])
        XCTAssertTrue(wait { rowsBelow() == rows + 1 }, "\(rows) rows became \(divider.value ?? "no value")")
    }

    func testCloseSheet() throws {
        try launchFresh()
        defer { app.terminate() }
        run("echo first")
        app.typeText("sleep 600\n")
        Thread.sleep(forTimeInterval: 2)
        let sheet = app.sheets.firstMatch
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), app.debugDescription)
        audit("close-sheet", front: sheet)
        app.typeKey(.escape, modifierFlags: [])
    }

    func testNotices() throws {
        try launchFresh()
        defer { app.terminate() }
        open("localhost:8999")
        XCTAssertTrue(app.staticTexts["Waiting for localhost:8999"].waitForExistence(timeout: 20), app.debugDescription)
        audit("notice-waiting")
        open("https://thrush-e2e.invalid/")
        XCTAssertTrue(app.windows.firstMatch.buttons["Try Again"].waitForExistence(timeout: 30), app.debugDescription)
        audit("notice-failed")
    }

    func testQuickTerminal() throws {
        try launchFresh()
        defer { app.terminate() }
        let item = app.statusItems["Quick Terminal"]
        XCTAssertTrue(item.waitForExistence(timeout: 10), app.debugDescription)
        item.click()
        let sheet = app.dialogs["Quick Terminal"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(sheet.textViews.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        audit("quick-terminal")
        item.click()
    }

    func testFind() throws {
        try launchFresh()
        defer { app.terminate() }
        run("echo findable")
        app.typeKey("f", modifierFlags: .command)
        let find = app.windows.firstMatch.searchFields.firstMatch
        XCTAssertTrue(find.waitForExistence(timeout: 10), app.debugDescription)
        app.typeText("findable")
        audit("find")
        app.typeKey(.escape, modifierFlags: [])
    }

    func testSettings() throws {
        try launchFresh()
        defer { app.terminate() }
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Record Hotkey"].waitForExistence(timeout: 10), app.debugDescription)
        audit("settings")
        app.typeKey("w", modifierFlags: .command)
    }

    func testUpdater() throws {
        try launchFresh()
        defer { app.terminate() }
        app.menuBars.menuBarItems["Thrush"].click()
        let check = app.menuItems["Check for Updates…"]
        XCTAssertTrue(check.waitForExistence(timeout: 10), app.debugDescription)
        audit("updater-menu", front: app.menuBars.menuBarItems["Thrush"].menus.firstMatch)
        check.click()
        let ok = app.buttons["OK"].firstMatch
        XCTAssertTrue(ok.waitForExistence(timeout: 20), app.debugDescription)
        audit("updater-alert", front: app.dialogs.firstMatch)
        ok.click()
    }

    /// Opens the app with a new terminal selected, since the server keeps the tabs of earlier tests and they come back.
    private func launchFresh() throws {
        try launch()
        app.typeKey("t", modifierFlags: .command)
    }

    /// Audits what's on screen, keeps a shot of it, and fails with every issue the audit finds that isn't one of the
    /// exceptions, each with the element it names. With a sheet, alert or menu in `front`, a person reads that, so only
    /// its own text needs to pass contrast, not the window's behind it, which is inactive or covered.
    private func audit(_ name: String, front: XCUIElement? = nil) {
        save(name, of: XCUIScreen.main)
        let front = front.map { front in
            XCTAssertTrue(front.exists, "\(name): nothing in front\n\(app.debugDescription)")
            func texts(_ snapshot: XCUIElementSnapshot) -> [CGRect] {
                (snapshot.elementType == .staticText ? [snapshot.frame] : []) + snapshot.children.flatMap(texts)
            }
            return (try? front.snapshot()).map(texts) ?? []
        }
        var issues: [String] = []
        do {
            try app.performAccessibilityAudit(for: .all) { issue in
                let element = issue.element.flatMap { $0.exists ? $0 : nil }
                var measured = ""
                if issue.auditType == .contrast, let element {
                    if let front, !front.contains(element.frame) { return true }
                    // The audit's own check misreads text over glass, so the text's contrast is measured as it shows.
                    let contrast = Self.contrast(of: element)
                    let text = (element.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? element.label
                    print(String(format: "CONTRAST %@: %.1f:1 '%@'", name, contrast, text))
                    if contrast >= 4.5 { return true }
                    measured = String(format: " (%.1f:1)", contrast)
                }
                if Self.exceptions.contains(where: { $0.matches(issue, element) }) { return true }
                issues.append(Self.describe(issue, element) + measured)
                return true
            }
        } catch {
            XCTFail("\(name): the audit couldn't run. \(error)")
        }
        XCTAssertTrue(issues.isEmpty, "\(name) has \(issues.count) issues:\n" + issues.joined(separator: "\n"))
    }

    /// What the audit finds that Thrush doesn't draw or name, each with its reason.
    private static let exceptions: [(reason: String, matches: (XCUIAccessibilityAuditIssue, XCUIElement?) -> Bool)] = [
        ("SwiftUI's Picker gives the audit no action, though VoiceOver and Full Keyboard Access open it, as a bare "
            + "Picker in an empty app shows.",
         { issue, element in issue.auditType == .action && element?.elementType == .popUpButton }),
        ("A page's window takes its host for a title, such as localhost:8999, which is its true name.",
         { issue, element in
             issue.auditType == .sufficientElementDescription && issue.compactDescription == "Label not human-readable"
                 && element?.elementType == .window
         }),
        ("A tooltip is the system's, and VoiceOver reads it as the help of the control under the pointer.",
         { issue, element in element?.elementType == .helpTag }),
        ("A tab that isn't selected titles itself in the secondary label color, as the Mac's own tab bars do, so the "
            + "selected one stands out. Increase Contrast strengthens it, and design.md makes the strip opaque then.",
         { issue, element in issue.auditType == .contrast && element?.elementType == .tab && element?.isSelected == false }),
    ]

    /// The contrast of an element's text as the screen shows it, the way a person reads it: the color farthest from
    /// the element's most common color, its background, leaving out the farthest 2% so a stray pixel doesn't decide it.
    private static func contrast(of element: XCUIElement) -> Double {
        guard let image = element.screenshot().image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data else { return 0 }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt32.self),
                                         count: image.width * image.height)
        func luminance(_ pixel: UInt32) -> Double {
            let linear = [0, 8, 16].map { shift -> Double in
                let value = Double((pixel >> UInt32(shift)) & 0xff) / 255
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        var counts: [UInt32: Int] = [:]
        for pixel in pixels { counts[pixel & 0xffffff, default: 0] += 1 }
        guard let background = counts.max(by: { $0.value < $1.value }).map({ luminance($0.key) }) else { return 0 }
        let ratios = pixels.map { pixel in
            let text = luminance(pixel & 0xffffff)
            return (max(text, background) + 0.05) / (min(text, background) + 0.05)
        }.sorted(by: >)
        return ratios[ratios.count / 50]
    }

    private static func describe(_ issue: XCUIAccessibilityAuditIssue, _ element: XCUIElement?) -> String {
        let kinds: [(XCUIAccessibilityAuditType, String)] = [
            (.contrast, "contrast"), (.elementDetection, "elementDetection"), (.hitRegion, "hitRegion"),
            (.sufficientElementDescription, "description"), (.action, "action"), (.parentChild, "parentChild"),
        ]
        let kind = kinds.first { issue.auditType.contains($0.0) }?.1 ?? "\(issue.auditType.rawValue)"
        let named = element.map { element in
            "type \(element.elementType.rawValue) label '\(element.label)' id '\(element.identifier)' "
                + "value '\(element.value ?? "")' frame \(element.frame)"
        } ?? "none"
        return "[\(kind)] \(issue.compactDescription) | \(named) | \(issue.detailedDescription)"
    }
}
