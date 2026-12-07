import AppKit
import XCTest

/// Opens folders in Thrush for Mac the ways Finder and the Dock do. Folders opened with the app, as a drop on its Dock
/// icon opens them, each open a tab at the end of the strip with the last one selected, and Thrush comes forward. A
/// link to a folder opens it. Finder's New Thrush Tab Here opens a tab in a package's folder, since a package is a file
/// to a person. Thrush takes only folders, so the system never hands it a file to open.
final class FinderTests: AppTestCase {

    func testFoldersFromFinderAndTheDockOpenTabs() throws {
        try launch()
        defer { app.terminate() }
        let bundle = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["THRUSH_APP"]))

        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "thrush-finder-\(UUID().uuidString.prefix(8))")
        let folders = ["alpha", "beta", "gamma"].map { root.appending(path: $0, directoryHint: .isDirectory) }
        for folder in folders { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? files.removeItem(at: root) }

        let home = output(of: "pwd")
        // A link to a folder opens it. LaunchServices may hand Thrush the folder the link names rather than the link.
        let linked = root.appending(path: "linked", directoryHint: .isDirectory)
        try files.createSymbolicLink(at: linked, withDestinationURL: folders[1])
        // A package is a file to a person, so New Thrush Tab Here opens its folder.
        let package = folders[2].appending(path: "Tool.app", directoryHint: .isDirectory)
        try files.createDirectory(at: package.appending(path: "Contents"), withIntermediateDirectories: true)

        // TextEdit's in front, as Finder would be, when the folders arrive.
        let textEdit = XCUIApplication(bundleIdentifier: "com.apple.TextEdit")
        textEdit.launchArguments = ["-NSShowAppCentricOpenPanelInsteadOfUntitledFile", "NO",
                                    "-ApplePersistenceIgnoreState", "YES"]
        textEdit.launch()
        defer { textEdit.terminate() }
        XCTAssertTrue(wait { self.frontmost == "com.apple.TextEdit" })

        // Two folders open as two tabs at the end, the second selected, and Thrush comes forward from behind TextEdit.
        open([folders[0], linked], with: bundle)
        let thrush = Bundle(url: bundle)?.bundleIdentifier
        XCTAssertTrue(wait { self.frontmost == thrush },
                      "Thrush should come forward. \(frontmost ?? "")")
        XCTAssertTrue(wait(timeout: 20) {
            let folder = self.output(of: "pwd")
            return folder.hasSuffix("/linked") || folder.hasSuffix("/beta")
        }, "The last folder's tab should be selected.")
        save("dropped")
        app.typeKey("[", modifierFlags: [.command, .shift])
        XCTAssertTrue(output(of: "pwd").hasSuffix("/alpha"), "The first folder should open in the tab before it.")
        app.typeKey("[", modifierFlags: [.command, .shift])
        XCTAssertEqual(output(of: "pwd"), home, "The folders' tabs should follow the tab that was open.")

        // New Thrush Tab Here, with a package, opens a tab in the package's folder.
        NSUpdateDynamicServices()
        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.writeObjects([package as NSURL])
        XCTAssertTrue(wait { NSPerformService("New Thrush Tab Here", pasteboard) },
                      "The Services menu should offer New Thrush Tab Here.")
        XCTAssertTrue(wait(timeout: 20) { self.output(of: "pwd").hasSuffix("/gamma") }, "The package's folder should open.")
        save("service")
    }

    private var frontmost: String? { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }

    private func open(_ urls: [URL], with bundle: URL) {
        let done = expectation(description: "open")
        NSWorkspace.shared.open(urls, withApplicationAt: bundle, configuration: .init()) { _, _ in done.fulfill() }
        wait(for: [done], timeout: 20)
    }

    /// Runs a command in the terminal that has the keyboard, and returns what it printed. Each run has its own marker,
    /// so an earlier run's line never answers.
    private func output(of command: String) -> String {
        let marker = "out-\(UUID().uuidString.prefix(6))"
        app.typeText("echo \(marker) $(\(command))\n")
        var line = ""
        XCTAssertTrue(wait(timeout: 20) {
            let text = self.app.textViews.allElementsBoundByIndex.filter(\.isHittable)
                .map { $0.value as? String ?? "" }.joined(separator: "\n")
            guard let found = text.split(separator: "\n").last(where: { $0.hasPrefix(marker) }) else { return false }
            line = found.dropFirst(marker.count + 1).trimmingCharacters(in: .whitespaces)
            return true
        }, "The terminal should print \(marker). \(app.debugDescription)")
        return line
    }
}
