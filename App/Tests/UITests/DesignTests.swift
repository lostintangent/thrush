import AppKit
import SwiftUI
import XCTest

/// Shows each surface docs/app/design.md draws, in the built app over the design's wallpaper, in Light and in Dark,
/// and again in each with Reduce Motion and Reduce Transparency. It only captures. A designer reads its frames and
/// its recording beside the design's.
@MainActor final class DesignTests: XCTestCase {
    private var app: XCUIApplication!
    private var dark = false
    /// Whether this pass runs with Reduce Motion and Reduce Transparency, which the harness set before it began.
    private var reduced = false
    private var look: String { (dark ? "dark" : "light") + (reduced ? "-reduced" : "") }

    func testLight() throws { try show(dark: false) }
    func testDark() throws { try show(dark: true) }
    func testLightReduced() throws { try show(dark: false, reduced: true) }
    func testDarkReduced() throws { try show(dark: true, reduced: true) }

    private func show(dark: Bool, reduced: Bool = false) throws {
        let env = ProcessInfo.processInfo.environment
        // It changes the desktop picture and the shell's prompt, so it runs only on a disposable hosted Mac.
        try XCTSkipUnless(env["THRUSH_HOSTED"] == "true", "The design run only runs on a hosted Mac.")
        self.dark = dark
        self.reduced = reduced
        try prepare()
        app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["THRUSH_APP"])))
        // The harness sets the Mac's own settings, and the arguments say the same to the app, so a recording never
        // depends on which of the two it reads.
        let reduces = reduced ? "YES" : "NO"
        app.launchArguments = ["-server", try XCTUnwrap(env["THRUSH_SERVER"]), "-reduceMotion", reduces,
                               "-reduceTransparency", reduces] + (dark ? ["-AppleInterfaceStyle", "Dark"] : [])
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 30), app.debugDescription)
        note("screen \(NSScreen.main?.frame ?? .zero) scale \(NSScreen.main?.backingScaleFactor ?? 0) window \(window.frame)")
        let workspace = NSWorkspace.shared
        note("this pass asks for reduced \(reduced), and the Mac says reduce motion \(workspace.accessibilityDisplayShouldReduceMotion)"
             + " reduce transparency \(workspace.accessibilityDisplayShouldReduceTransparency)"
             + " increase contrast \(workspace.accessibilityDisplayShouldIncreaseContrast)")

        // The window: a project's tab, Vim, a page and a program that prints while its tab is away.
        type("cd ~/thrush && clear && ./build.sh\n")
        pause(1.5)
        save("one-tab")
        app.typeKey("t", modifierFlags: .command)
        pause(1.5)
        type("cd ~/thrush && vim Prompt.swift\n")
        pause(1.5)
        app.typeKey("l", modifierFlags: .command)
        pause(0.8)
        type(try XCTUnwrap(env["THRUSH_PAGE"]) + "design\n")
        pause(3)
        save("web")
        // A page's controls show while the pointer is in the strip's row.
        point(x: window.frame.maxX - 160, y: window.frame.minY + 26).hover()
        pause(1)
        save("web-controls")
        point(x: window.frame.minX + 600, y: window.frame.minY + 300).hover()
        app.typeKey("t", modifierFlags: .command)
        pause(1.5)
        type("cd ~/toy-box && clear && sleep 6 && echo done\n")
        pause(0.5)
        app.typeKey("1", modifierFlags: .command)
        pause(8)
        save("window")

        // The strip: a tab under the pointer, then a ring on the first tab and a bell on the last while Vim's is
        // selected.
        let tabs = window.frame
        point(x: tabs.minX + 330, y: tabs.minY + 26).hover()
        pause(1)
        save("strip-hover")
        app.typeKey("4", modifierFlags: .command)
        pause(0.8)
        type("(sleep 3; printf '\\a') &\n")
        app.typeKey("1", modifierFlags: .command)
        pause(0.8)
        type("printf '\\e]9;4;1;60\\e\\\\'\n")
        app.typeKey("2", modifierFlags: .command)
        point(x: tabs.minX + 600, y: tabs.minY + 300).hover()
        pause(4)
        save("strip-marks")
        app.typeKey("1", modifierFlags: .command)
        pause(1)
        type("printf '\\e]9;4;0\\e\\\\'; clear; ./build.sh\n")
        pause(1)

        // Splits: Vim on the left, a build at the top right and a dev server under it.
        app.typeKey("d", modifierFlags: .command)
        pause(1.5)
        type("clear && ./build.sh\n")
        pause(1)
        save("split-two")
        app.typeKey("d", modifierFlags: [.command, .shift])
        pause(1.5)
        type("cd ~/thrush/site && clear && ./serve.sh\n")
        pause(1)
        app.typeKey(.leftArrow, modifierFlags: [.command, .option])
        pause(0.8)
        type("clear && vim Prompt.swift\n")
        pause(1.5)
        save("splits-vim-focused")
        app.typeKey(.rightArrow, modifierFlags: [.command, .option])
        pause(0.5)
        app.typeKey(.downArrow, modifierFlags: [.command, .option])
        pause(1)
        save("splits")

        // The location field, with what the terminals printed listed under it.
        app.typeKey("l", modifierFlags: .command)
        pause(1.2)
        save("field-empty")
        type("lo")
        pause(1)
        save("field")
        app.typeKey(.escape, modifierFlags: [])
        pause(0.8)

        // The palette: as it opens, with a few letters typed, with nothing found, and as the list of themes.
        note("palette opens at \(Date().timeIntervalSince(started))")
        app.typeKey("p", modifierFlags: [.command, .shift])
        pause(1.2)
        save("palette")
        type("sp")
        pause(0.8)
        save("palette-typed")
        type("zzzz")
        pause(0.8)
        save("palette-no-matches")
        for _ in 0..<6 { app.typeKey(.delete, modifierFlags: []) }
        type("theme")
        pause(0.8)
        app.typeKey(.return, modifierFlags: [])
        pause(1)
        save("themes")
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.downArrow, modifierFlags: [])
        pause(1)
        save("themes-preview")
        note("palette closes at \(Date().timeIntervalSince(started))")
        app.typeKey(.escape, modifierFlags: [])
        pause(1)

        // Zoom, and back.
        app.typeKey(.return, modifierFlags: [.command, .shift])
        pause(1.2)
        save("zoomed")
        app.typeKey(.return, modifierFlags: [.command, .shift])
        pause(1.2)

        // A divider held where it's dragged, for the size badge, and a split held over another's edge, for the slab.
        // Their frames come from the recording, since a screenshot waits for the gesture to end.
        let frames = visibleTerminals().map(\.frame).sorted { $0.minX < $1.minX }
        if let left = frames.first, frames.count == 3 {
            let divider = point(x: left.maxX + 0.5, y: left.midY)
            note("divider drag starts at \(Date().timeIntervalSince(started))")
            divider.click(forDuration: 0.3, thenDragTo: divider.withOffset(CGVector(dx: -40, dy: 0)), withVelocity: 120,
                          thenHoldForDuration: 1.5)
            note("divider drag ended at \(Date().timeIntervalSince(started))")
            save("divider-dragged")
            pause(1)
            // The drag moved the divider, so the frames are read again.
            let moved = visibleTerminals().map(\.frame).sorted { $0.minX < $1.minX }
            let vim = moved.first ?? left
            let moving = moved.max { $0.minY < $1.minY } ?? left
            let handle = point(x: moving.midX, y: moving.minY + 5)
            let edge = point(x: vim.minX + vim.width * 0.86, y: vim.minY + vim.height * 0.5)
            note("split move starts at \(Date().timeIntervalSince(started))")
            handle.click(forDuration: 0.4, thenDragTo: edge, withVelocity: 160, thenHoldForDuration: 2)
            note("split move ended at \(Date().timeIntervalSince(started))")
            pause(1)
            save("split-moved")
        }

        // New Tab's menu, a new split and a closing one, whose motion the recording keeps.
        let newTab = window.menuButtons["New Tab"]
        if newTab.exists {
            newTab.rightClick()
            pause(0.8)
            save("new-tab-menu", screen: true)
            app.typeKey(.escape, modifierFlags: [])
        }
        pause(0.6)
        note("split opens at \(Date().timeIntervalSince(started))")
        app.typeKey("d", modifierFlags: .command)
        pause(1.5)
        note("split closes at \(Date().timeIntervalSince(started))")
        app.typeKey("w", modifierFlags: .command)
        pause(1.5)
        note("tab opens at \(Date().timeIntervalSince(started))")
        app.typeKey("t", modifierFlags: .command)
        pause(1.5)
        note("tab closes at \(Date().timeIntervalSince(started))")
        app.typeKey("w", modifierFlags: .command)
        pause(1.5)
        note("selection moves at \(Date().timeIntervalSince(started))")
        app.typeKey("3", modifierFlags: .command)
        pause(1.2)
        app.typeKey("1", modifierFlags: .command)
        pause(1.2)

        // A tab's menu, and the tab pinned.
        point(x: tabs.minX + 330, y: tabs.minY + 26).rightClick()
        pause(0.8)
        save("tab-menu", screen: true)
        if let pin = shown("Pin Tab") { pin.click() } else { app.typeKey(.escape, modifierFlags: []) }
        pause(1.2)
        save("strip-pinned")

        // Closing a tab whose program is running asks first.
        app.typeKey("t", modifierFlags: .command)
        pause(1.5)
        type("cd ~/thrush && clear && sleep 600\n")
        pause(1.5)
        app.typeKey("w", modifierFlags: .command)
        pause(1.2)
        save("closing")
        app.typeKey(.escape, modifierFlags: [])
        pause(1)

        // Pasting several lines into a program that would run each one asks first, in a box eight lines tall.
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString((1...12).map { "git checkout release/0.\($0)" }.joined(separator: "\n"), forType: .string)
        app.typeKey("t", modifierFlags: .command)
        pause(1.5)
        type("cd ~/thrush && clear && cat\n")
        pause(1.2)
        app.typeKey("v", modifierFlags: .command)
        pause(1.5)
        save("pasting")
        app.typeKey(.escape, modifierFlags: [])
        pause(1)

        // The field over a full row, where the tabs narrow to make room for it. Then a local address nothing
        // answers yet, and one that can't be opened.
        save("strip-full")
        note("field opens at \(Date().timeIntervalSince(started))")
        app.typeKey("l", modifierFlags: .command)
        pause(1.2)
        save("field-full")
        type("localhost:5999\n")
        pause(2.5)
        save("page-waiting")
        app.typeKey("l", modifierFlags: .command)
        pause(0.8)
        type("http://thrush.invalid/\n")
        pause(5)
        save("page-failed")

        // A tab torn off onto an edge, its split carried off every window, and that window's tab dropped back in the
        // strip. Each drag is held where it ends before the drop, so the recording keeps the chip with the slab, the
        // small window or the gap that shows there. The window is made shorter first, so the desktop under it has
        // room. The drags go by the screen's points, since a window's own coordinates follow whichever is in front.
        app.typeKey("2", modifierFlags: .command)
        pause(1.5)
        let bottom = point(x: tabs.midX, y: tabs.maxY - 2)
        bottom.click(forDuration: 0.3, thenDragTo: bottom.withOffset(CGVector(dx: 0, dy: -260)), withVelocity: 300,
                     thenHoldForDuration: 0.3)
        pause(1.2)
        let home = app.windows.firstMatch.frame
        note("the window for the moves is \(home)")
        let screen = app.menuBars.firstMatch.coordinate(withNormalizedOffset: .zero)
        let at = { (x: CGFloat, y: CGFloat) in screen.withOffset(CGVector(dx: x, dy: y)) }
        save("moves-before", screen: true)

        note("tear off starts at \(Date().timeIntervalSince(started))")
        at(home.minX + 376, home.minY + 26).click(forDuration: 0.4, thenDragTo: at(home.maxX - 40, home.midY + 30),
                                                  withVelocity: 200, thenHoldForDuration: 1.5)
        note("tear off ended at \(Date().timeIntervalSince(started))")
        pause(1.5)
        save("tab-on-edge", screen: true)

        note("split off starts at \(Date().timeIntervalSince(started))")
        at(home.maxX - 110, home.minY + 57).click(forDuration: 0.4, thenDragTo: at(home.minX + 560, home.maxY + 60),
                                                  withVelocity: 200, thenHoldForDuration: 1.5)
        note("split off ended at \(Date().timeIntervalSince(started))")
        pause(1.5)
        save("split-off", screen: true)

        if let own = app.windows.allElementsBoundByIndex.map(\.frame).first(where: { $0 != home }) {
            note("the window the split opened is \(own)")
            note("drop back starts at \(Date().timeIntervalSince(started))")
            at(own.minX + 160, own.minY + 26).click(forDuration: 0.4, thenDragTo: at(home.minX + 300, home.minY + 26),
                                                    withVelocity: 200, thenHoldForDuration: 1.5)
            note("drop back ended at \(Date().timeIntervalSince(started))")
            pause(1.5)
            save("drop-back", screen: true)
        }
    }

    private let started = Date()

    /// Puts the design's wallpaper on the desktop. The harness writes the design's prompt and programs and sets the
    /// appearance, since this runner is sandboxed.
    private func prepare() throws {
        let files = FileManager.default
        guard let screen = NSScreen.main else { return }
        let renderer = ImageRenderer(content: Wallpaper(dark: dark).frame(width: screen.frame.width, height: screen.frame.height))
        renderer.scale = screen.backingScaleFactor
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        let picture = files.temporaryDirectory.appending(path: "thrush-design-\(dark ? "dark" : "light").png")
        try data.write(to: picture)
        try NSWorkspace.shared.setDesktopImageURL(picture, for: screen, options: [:])
        Thread.sleep(forTimeInterval: 2)
    }

    private func type(_ text: String) { app.typeText(text) }

    private func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    private func point(x: CGFloat, y: CGFloat) -> XCUICoordinate {
        let window = app.windows.firstMatch
        return window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: x - window.frame.minX, dy: y - window.frame.minY))
    }

    private func visibleTerminals() -> [XCUIElement] {
        app.textViews.allElementsBoundByIndex.filter { $0.exists && $0.isHittable }
    }

    /// A menu item on screen, rather than its namesake in the menu bar.
    private func shown(_ title: String) -> XCUIElement? {
        let items = app.menuItems.matching(NSPredicate(format: "title == %@", title))
        return items.allElementsBoundByIndex.first { $0.isHittable }
    }

    private func note(_ text: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = "note \(text)"
        attachment.lifetime = .keepAlways
        add(attachment)
        print("design: \(text)")
    }

    /// Saves the window with 24 pt of the desktop around it, as the design's frames have, or the whole screen.
    private func save(_ name: String, screen whole: Bool = false) {
        Thread.sleep(forTimeInterval: 0.4)
        let shot = XCUIScreen.main.screenshot()
        var data = shot.pngRepresentation
        let window = app.windows.firstMatch.frame
        if !whole, let screen = NSScreen.main, let full = shot.image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let scale = CGFloat(full.width) / screen.frame.width
            let around = window.insetBy(dx: -24, dy: -24)
            let crop = CGRect(x: around.minX * scale, y: around.minY * scale, width: around.width * scale,
                              height: around.height * scale).integral
            if let cropped = full.cropping(to: crop),
               let png = NSBitmapImageRep(cgImage: cropped).representation(using: .png, properties: [:]) {
                data = png
            }
        }
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        attachment.name = "thrush-e2e__design-\(look)-\(name)__"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// The stand-in desktop behind every frame in docs/app/design.md.
private struct Wallpaper: View {
    var dark: Bool
    var body: some View {
        let colors: [Color] = dark
            ? [Color(red: 0.05, green: 0.09, blue: 0.24), Color(red: 0.13, green: 0.20, blue: 0.55), Color(red: 0.42, green: 0.16, blue: 0.52),
               Color(red: 0.03, green: 0.25, blue: 0.42), Color(red: 0.22, green: 0.35, blue: 0.80), Color(red: 0.85, green: 0.36, blue: 0.38),
               Color(red: 0.02, green: 0.10, blue: 0.20), Color(red: 0.10, green: 0.42, blue: 0.56), Color(red: 0.96, green: 0.62, blue: 0.28)]
            : [Color(red: 0.62, green: 0.80, blue: 0.98), Color(red: 0.74, green: 0.72, blue: 0.98), Color(red: 0.98, green: 0.72, blue: 0.84),
               Color(red: 0.52, green: 0.86, blue: 0.94), Color(red: 0.84, green: 0.88, blue: 1.00), Color(red: 1.00, green: 0.80, blue: 0.70),
               Color(red: 0.42, green: 0.74, blue: 0.96), Color(red: 0.66, green: 0.92, blue: 0.88), Color(red: 1.00, green: 0.88, blue: 0.62)]
        MeshGradient(width: 3, height: 3,
                     points: [[0, 0], [0.5, 0], [1, 0], [0, 0.5], [0.55, 0.45], [1, 0.5], [0, 1], [0.5, 1], [1, 1]],
                     colors: colors)
    }
}
