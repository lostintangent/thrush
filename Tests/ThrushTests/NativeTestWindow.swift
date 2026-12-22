import Foundation
import Testing
@testable import Thrush
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The synchronized renderer accepts a generation only while its viewport belongs to a window.
func mountTestView(_ view: TerminalMetalView) -> AnyObject {
    #if os(macOS)
    let window = testWindow(view.bounds)
    window.contentView = view
    #else
    let window = testWindow(view.frame)
    window.addSubview(view)
    #endif
    return window
}

#if os(iOS)
/// A window for a test's views. The test process isn't an app, so it has no scene to make a window in, and makes one
/// from a frame, as UIKit deprecates for apps.
func testWindow(_ frame: CGRect) -> UIWindow { UIWindow(frame: frame) }
#endif

#if os(macOS)
/// A window for a test's views. An uncovered one stays so, as a window the window server hasn't yet reported covered
/// does.
func testWindow(_ frame: CGRect, style: NSWindow.StyleMask = .borderless,
                uncovered: Bool = false) -> NSWindow {
    _ = NSApplication.shared
    let window = (uncovered ? UncoveredWindow.self : NSWindow.self)
        .init(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    return window
}

private final class UncoveredWindow: NSWindow {
    override var occlusionState: OcclusionState { .visible }
}
#endif

/// How long a test waits for a state before it calls the wait a hang. A loaded Mac or simulator can hold a test
/// process for tens of seconds, so a test fails when what it waits for never comes, never because it came late.
let hang = Duration.seconds(60)

/// Waits until `condition` holds, letting the main run loop and other tasks run between looks, and fails the test
/// as a hang if it never does.
func waitFor(_ what: String, sourceLocation: SourceLocation = #_sourceLocation,
             until condition: () async throws -> Bool) async throws {
    let end = ContinuousClock.now + hang
    while try await !condition() {
        try #require(ContinuousClock.now < end, "Never happened in \(hang): \(what)", sourceLocation: sourceLocation)
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// Runs the main run loop until `done`, so an animation ends, or until a wait would count as a hang.
func waitUntil(_ done: () -> Bool) {
    let end = ContinuousClock.now + hang
    while !done(), ContinuousClock.now < end { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
}

/// The first view under `view`, searching depth first, that is a `T` and `matches`.
func descendant<T: PlatformView>(_ type: T.Type, in view: PlatformView,
                                 where matches: (T) -> Bool = { _ in true }) -> T? {
    for subview in view.subviews {
        if let match = subview as? T, matches(match) { return match }
        if let match = descendant(type, in: subview, where: matches) { return match }
    }
    return nil
}

/// Waits for a `T` to mount under `view`, and returns the first one.
func mounted<T: PlatformView>(_ type: T.Type, in view: PlatformView,
                              sourceLocation: SourceLocation = #_sourceLocation) async throws -> T {
    try await waitFor("\(T.self) mounting", sourceLocation: sourceLocation) { descendant(type, in: view) != nil }
    return try #require(descendant(type, in: view), sourceLocation: sourceLocation)
}

/// Gives the view a canvas `rows` rows tall, so a terminal with that many rows is the grid it measures and no resize
/// waits for an answer.
func fit(_ view: TerminalMetalView, rows: Int) {
    #if os(macOS)
    view.layoutSubtreeIfNeeded()
    #else
    view.layoutIfNeeded()
    #endif
    guard let metrics = view.metrics else { return }
    let height = CGFloat(2 * Int(metrics.y(0)) + rows * metrics.rowHeightPixels) / metrics.scale
    #if os(macOS)
    view.window?.setContentSize(CGSize(width: view.frame.width, height: height))
    view.setFrameSize(CGSize(width: view.frame.width, height: height))
    view.layoutSubtreeIfNeeded()
    #else
    view.frame.size.height = height
    view.layoutIfNeeded()
    #endif
}
