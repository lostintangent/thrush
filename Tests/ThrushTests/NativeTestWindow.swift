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
