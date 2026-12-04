import Foundation
import XCTest

/// Opens the web link Claude Code's trust prompt sends through real touches on the end-to-end test app. A long press
/// lifts it into its context menu, and a tap opens it in Safari.
@MainActor final class PhoneLinkTests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "app.thrush.e2e")
    private let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
    private var endpoint = ""

    func testDarkLinks() throws {
        continueAfterFailure = false
        XCUIDevice.shared.appearance = .dark
        XCUIDevice.shared.orientation = .portrait
        endpoint = try XCTUnwrap(ProcessInfo.processInfo.environment["THRUSH_CAPTURE_ENDPOINT"])
        // The test starts with Safari closed, so the system launches it for the link.
        safari.terminate()
        app.launchArguments = ["--endpoint", endpoint, "--test", "links", "--hide-keyboard", "--capture-state"]
        launchApp()
        let guide = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH 'Security guide'")).firstMatch
        XCTAssertTrue(guide.waitForExistence(timeout: 15), app.debugDescription)
        try screenshot("links-dark-rest")
        let start = Date.now.timeIntervalSince1970
        let row = guide.frame.height

        // A long press lifts the web link into the system context menu rather than selecting a word.
        point(x: guide.frame.minX + row * 2.5, y: guide.frame.midY).press(forDuration: 0.8)
        let copyLink = item("Copy Link")
        XCTAssertTrue(copyLink.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(item("Open Link").exists)
        XCTAssertFalse(app.staticTexts["Selected text"].exists, "A long press on a link shouldn't select a word.")
        try screenshot("links-dark-preview")
        copyLink.tap()
        XCTAssertTrue(copyLink.waitForNonExistence(timeout: 5))
        try finishClip("links-dark", since: start)

        // A tap opens a web link through SwiftUI's openURL, which the system hands to Safari. The app reports
        // each link it hands off and the system's answer, so a Safari that never comes forward says where the
        // link stopped. A loaded Mac has taken 53 s to start Safari after accepting a link, so it gets two minutes.
        let earlier = try handoffs().count
        point(x: guide.frame.minX + row * 2.5, y: guide.frame.midY).tap()
        if safari.wait(for: .runningForeground, timeout: 120) { return }
        let handed = try handoffs().dropFirst(earlier).map { handoff in
            switch handoff.accepted {
            case true?: "\(handoff.url) to the system, which accepted it but never brought Safari forward"
            case false?: "\(handoff.url) to the system, which declined it"
            case nil: "\(handoff.url) to the system, which never answered"
            }
        }
        let states = "Safari is \(describe(safari.state)) and Thrush is \(describe(app.state))."
        XCTFail(handed.isEmpty ? "Thrush never handed the Security guide to the system. " + states
            : "Thrush handed \(handed.joined(separator: " and ")). " + states)
    }

    /// Every link the app has handed to the system since the mock server started.
    private struct Handoff: Decodable { let url: String, accepted: Bool? }

    private func handoffs() throws -> [Handoff] {
        try JSONDecoder().decode([Handoff].self, from: Data(contentsOf: URL(string: endpoint + "/opened")!))
    }

    private func describe(_ state: XCUIApplication.State) -> String {
        switch state {
        case .notRunning: "not running"
        case .runningBackgroundSuspended: "suspended"
        case .runningBackground: "in the background"
        case .runningForeground: "in front"
        default: "in an unknown state"
        }
    }

    private func point(x: CGFloat, y: CGFloat) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }

    private func item(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private func screenshot(_ name: String) throws {
        save(XCUIScreen.main.screenshot().pngRepresentation, name: name, type: "public.png")
    }

    private func finishClip(_ name: String, since start: TimeInterval) throws {
        save(try JSONEncoder().encode([start, Date.now.timeIntervalSince1970]), name: name, type: "public.json")
    }

    /// The simulator can fail to start or stop the app before any of Thrush runs. A launch it fails that way gets one
    /// more try, which this logs on a line the runner names in checks.json. Any other launch failure fails the test.
    private static let simulatorLaunchFailures = ["does not have a process ID", "Failed to terminate"]
    private var launchFailure: String?
    private var retryingLaunch = false

    override func record(_ issue: XCTIssue) {
        // A launch the simulator fails can record more issues on its way out, which belong to the same failure.
        if retryingLaunch, launchFailure != nil
            || Self.simulatorLaunchFailures.contains(where: issue.compactDescription.contains) {
            launchFailure = launchFailure ?? issue.compactDescription
            return
        }
        super.record(issue)
    }

    private func launchApp() {
        launchFailure = nil
        retryingLaunch = true
        app.launch()
        retryingLaunch = false
        if let launchFailure {
            print("Retrying after the simulator failed: launch: \(launchFailure)")
            app.launch()
        }
    }

    private func save(_ data: Data, name: String, type: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: type)
        attachment.name = "thrush-e2e__" + name + "__"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
