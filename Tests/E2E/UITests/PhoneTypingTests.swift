import Foundation
import XCTest

/// Taps the keys the app benchmark asks for on the software keyboard, so its typing takes the path a person's does.
/// The app writes each request beside its report once the previous echo is drawn, and removes it after the last.
@MainActor final class PhoneTypingTests: XCTestCase {
    func testTyping() throws {
        continueAfterFailure = false
        let report = try XCTUnwrap(ProcessInfo.processInfo.environment["THRUSH_BENCHMARK_REPORT"])
        let request = URL(fileURLWithPath: report + ".key")
        let app = XCUIApplication(bundleIdentifier: "app.thrush.e2e")
        var tapped = 0
        var deadline = Date.now + 120
        while true {
            let text = try? String(contentsOf: request, encoding: .utf8)
            if text == nil, tapped > 0 { return }
            if let text {
                let fields = text.split(whereSeparator: \.isWhitespace)
                guard fields.count == 2, let number = Int(fields[0]) else {
                    return XCTFail("Unreadable request \(text.debugDescription).")
                }
                if number > tapped {
                    let character = String(fields[1])
                    let key = app.keyboards.keys[character]
                    guard key.waitForExistence(timeout: 30) else {
                        return XCTFail("The software keyboard has no \(character) key. A connected hardware keyboard "
                                       + "hides it.\n\(app.debugDescription)")
                    }
                    guard key.isHittable else {
                        return XCTFail("Something covers the software keyboard's \(character) key.\n\(app.debugDescription)")
                    }
                    key.tap()
                    tapped = number
                    deadline = Date.now + 60
                }
            }
            guard Date.now < deadline else {
                return XCTFail(tapped == 0 ? "The app didn't ask for a key within 120 s."
                                           : "The app didn't ask for another key within 60 s after \(tapped).")
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }
}
