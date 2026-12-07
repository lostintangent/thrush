import AppKit
import SwiftUI

/// The AppKit window that shows one of the workspace's windows. It keeps the window's frame for the next launch,
/// tells the workspace when the window comes to the front or a person closes it, and moves the keyboard between
/// splits.
///
/// Each split marks its place with a ``Marker``. A click inside a split focuses it, and focusing a split gives the
/// keyboard to the view that takes it at the split's center, below the strip.
@MainActor final class WindowController: NSWindowController, NSWindowDelegate {
    let model: Window
    /// Where the strip's tabs are and where they're going.
    let strip = StripMotion()
    private var markers: [UUID: Weak] = [:]
    private var monitor: Any?
    private var pendingFocus: UUID?
    private var focusing: Task<Void, Never>?

    private struct Weak { weak var view: NSView? }

    /// The name the window's frame is saved under.
    static func frameName(_ id: UUID) -> String { "Window \(id)" }

    init(window model: Window, frame: CGRect? = nil) {
        self.model = model
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        // The strip draws the window's whole titlebar, and an empty toolbar seats the window buttons in its row.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbar = NSToolbar(identifier: "Strip")
        window.toolbarStyle = .unified
        window.isOpaque = false
        window.backgroundColor = .clear
        window.minSize = CGSize(width: 420, height: 200)
        super.init(window: window)
        let content = ContentView(rootView: WindowContent(window: model, controller: self))
        content.sceneBridgingOptions = [.title]
        content.sizingOptions = []
        window.contentView = content
        // The empty toolbar centers the window buttons in the strip's 52 points but keeps 14 more below them, so the
        // terminals' grids start right under the strip.
        let toolbar = window.frame.height - window.contentLayoutRect.maxY
        content.additionalSafeAreaInsets.top = StripMotion.height - toolbar
        window.delegate = self
        let name = Self.frameName(model.id)
        if let frame {
            window.setFrame(Self.onScreen(frame), display: false)
        } else if !window.setFrameUsingName(name) {
            place(window)
        }
        window.setFrameAutosaveName(name)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            MainActor.assumeIsolated {
                if let self, event.window === self.window { self.click(at: event.locationInWindow) }
            }
            return event
        }
    }

    required init?(coder: NSCoder) { nil }

    /// Puts a new window a step down and across from the one in front, or in the middle of the screen.
    private func place(_ window: NSWindow) {
        guard let front = NSApp.mainWindow, front !== window else { return window.center() }
        window.setFrame(front.frame, display: false)
        window.setFrameTopLeftPoint(front.cascadeTopLeft(from: CGPoint(x: front.frame.minX, y: front.frame.maxY)))
    }

    /// Moves a frame inside the visible part of the screen its top leading corner is on.
    private static func onScreen(_ frame: CGRect) -> CGRect {
        let corner = CGPoint(x: frame.minX, y: frame.maxY)
        guard let visible = (NSScreen.screens.first { $0.frame.contains(corner) } ?? NSScreen.main)?.visibleFrame
        else { return frame }
        var frame = frame
        frame.size = CGSize(width: min(frame.width, visible.width), height: min(frame.height, visible.height))
        frame.origin = CGPoint(x: min(max(frame.minX, visible.minX), visible.maxX - frame.width),
                               y: min(max(frame.minY, visible.minY), visible.maxY - frame.height))
        return frame
    }

    func windowDidBecomeMain(_ notification: Notification) {
        Workspace.shared.mainWindow = model
    }

    func windowWillClose(_ notification: Notification) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        Workspace.shared.windowWillClose(model)
        // ⇧⌘T makes a new window under the same name, which only one window can hold at a time.
        window?.setFrameAutosaveName("")
        // The window's views hold its controller, so they go with it.
        window?.contentView = nil
    }

    // MARK: Focus

    /// Gives the keyboard to a split once it's in place. SwiftUI places a new split's views after this update, and
    /// the splits around it may still be moving aside over it, so the keyboard waits up to a second for the split's
    /// own view to come out on top.
    func focus(_ split: UUID) {
        pendingFocus = split
        focusing?.cancel()
        focusing = Task { @MainActor in
            await Task.yield()
            let deadline = ContinuousClock.now + .seconds(1)
            while pendingFocus == split, !Task.isCancelled {
                if let view = responder(in: split) {
                    if window?.firstResponder !== view { window?.makeFirstResponder(view) }
                    pendingFocus = nil
                } else if ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(16))
                } else {
                    return
                }
            }
        }
    }

    /// The view that takes the keyboard at the middle of a split's part below the strip, once it lies inside the
    /// split.
    private func responder(in split: UUID) -> NSView? {
        guard let window, let content = window.contentView, let marker = markers[split]?.view,
              marker.window === window else { return nil }
        let frame = marker.convert(marker.bounds, to: nil)
        let below = frame.divided(atDistance: max(0, frame.maxY - (content.frame.maxY - StripMotion.height)),
                                  from: .maxYEdge).remainder
        let center = CGPoint(x: below.midX, y: below.midY)
        var view = content.hitTest(content.superview?.convert(center, from: nil) ?? center)
        while let candidate = view, !candidate.acceptsFirstResponder { view = candidate.superview }
        guard let view, view !== content, frame.insetBy(dx: -1, dy: -1).contains(view.convert(view.bounds, to: nil))
        else { return nil }
        return view
    }

    /// Focuses the selected tab's split under a click, which takes the keyboard itself. A zoomed split covers the
    /// rest, so a click there stays with it.
    private func click(at point: CGPoint) {
        let tab = model.selectedTab
        guard !tab.isZoomed, let content = window?.contentView else { return }
        let local = content.convert(point, from: nil)
        let point = CGPoint(x: local.x, y: content.isFlipped ? local.y : content.bounds.height - local.y)
        if let split = SplitsView.split(at: point, in: tab.tree, bounds: content.bounds) { tab.focus = split }
    }

    fileprivate func mark(_ split: UUID, with view: NSView) {
        markers = markers.filter { $0.value.view != nil }
        markers[split] = Weak(view: view)
        if pendingFocus == split { focus(split) }
    }

    /// The window's SwiftUI content, which takes every press itself. The toolbar's band reaches 14 points below the
    /// strip, where a press would otherwise move the window rather than a split's handle or a divider. The strip's
    /// empty row moves the window on its own.
    private final class ContentView: NSHostingView<WindowContent> {
        override var mouseDownCanMoveWindow: Bool { false }
    }

    /// A view behind a split that marks where it is in the window.
    struct Marker: NSViewRepresentable {
        let controller: WindowController
        let split: UUID

        func makeNSView(context: Context) -> NSView { Probe(controller: controller, split: split) }
        func updateNSView(_ view: NSView, context: Context) {}

        private final class Probe: NSView {
            let controller: WindowController
            let split: UUID
            init(controller: WindowController, split: UUID) {
                self.controller = controller
                self.split = split
                super.init(frame: .zero)
            }
            required init?(coder: NSCoder) { nil }
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                if window != nil { controller.mark(split, with: self) }
            }
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
        }
    }
}
