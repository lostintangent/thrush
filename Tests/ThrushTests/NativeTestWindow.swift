import Foundation
@testable import Thrush
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The synchronized renderer accepts a generation only while its viewport belongs to a window.
@MainActor func mountTestView(_ view: TerminalMetalView) -> AnyObject {
    #if os(macOS)
    _ = NSApplication.shared
    let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = view
    #else
    let window = UIWindow(frame: view.frame)
    window.addSubview(view)
    #endif
    return window
}

/// Runs the main run loop until `done`, so an animation ends, for at most two seconds.
@MainActor func waitUntil(_ done: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: 2)
    while !done(), Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
}

/// Gives the view a canvas `rows` rows tall, so a terminal with that many rows is the grid it measures and no resize
/// waits for an answer.
@MainActor func fit(_ view: TerminalMetalView, rows: Int) {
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
