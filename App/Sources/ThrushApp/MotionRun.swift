import AppKit
import QuartzCore
import SwiftUI

/// The app's benchmark. Launched with `--motion-run` and a file, the app plays every motion in the design at real speed,
/// with a half-second rest after each, times the main thread's work in every display frame, writes what it measured to
/// the file and quits. `--each` and a number of seconds repeats each round of motions for that long.
///
/// The run plays in process. It presses, drags and clicks the strip with events sent to the window, and calls the
/// actions the menus and keys call for the rest, so it needs no permission and never moves the pointer.
/// `scripts/bench-app.sh` plays it on a copy of the app.
@MainActor enum MotionRun {
    static let argument = "--motion-run"

    /// Starts the run once the app has opened its windows, when the app was launched for one.
    static func installIfRequested() {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else { return }
        let output = URL(filePath: arguments[index + 1])
        let each = arguments.firstIndex(of: "--each").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
            .flatMap(Double.init) ?? 0
        NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil,
                                               queue: .main) { _ in
            Task { @MainActor in
                let report = await Player(each: each).play()
                do {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    try encoder.encode(report).write(to: output, options: .atomic)
                } catch {
                    FileHandle.standardError.write(Data("The motion run couldn't write its report: \(error)\n".utf8))
                }
                // Off the main queue, since the app's quit finishes on it while terminate waits.
                RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            }
        }
    }

    struct Report: Encodable {
        /// The display's frame interval while the run played, in milliseconds.
        var frameInterval: Double
        var moments: [Moment]
        /// The moments that didn't do what they play, whose frames measured something else.
        var failures: [String]
    }

    /// Every time one of the design's moments played, measured together.
    struct Moment: Encodable {
        var name: String
        /// The wall-clock time each play started, to find its frames in a recording.
        var starts: [String]
        /// Display frames from each start until its rest.
        var frames: Int
        /// Frames the display showed without a new one from the app, because its main thread was still busy.
        var missedFrames: Int
        /// The most and the 95th percentile of the main thread's work in one frame, as the processor time it used, in
        /// milliseconds. Processor time leaves out the time other processes took the core, which wall time would count.
        var maximumWork: Double
        var p95Work: Double
    }

    /// Plays the design's moments in rounds that each end where they began, and times each frame.
    @MainActor private final class Player {
        private let each: Double
        private let stopwatch = Stopwatch()
        private var moments: [(moment: Moment, work: [Double])] = []
        /// The moments that didn't do what they play, by start and name.
        private var failures: [String] = []
        private let workspace = Workspace.shared
        private var window: Window!
        private var nsWindow: NSWindow!
        private var strip: StripMotion!
        private let clockFormat = {
            let format = ISO8601DateFormatter()
            format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            format.timeZone = .current
            return format
        }()

        init(each: Double) {
            self.each = each
        }

        func play() async -> Report {
            await rest(1)
            guard let window = workspace.mainWindow ?? workspace.windows.first,
                  let controller = workspace.controller(of: window), let nsWindow = controller.window else {
                return Report(frameInterval: 0, moments: [], failures: ["The run found no window to play in"])
            }
            self.window = window
            self.nsWindow = nsWindow
            strip = controller.strip
            stopwatch.start(on: nsWindow)
            await rest(0.5)
            while window.tabs.count < 5 { await play("New Tab") { self.newTab() } }

            await round {
                await self.play("New Tab") { self.newTab() }
                await self.play("Close") {
                    let count = window.tabs.count
                    await self.click(self.strip.closeFrame(of: self.strip.rows[count - 1]))
                    return window.tabs.count == count - 1
                }
                await self.play("Tabs grow back", for: 0.8) { self.strip.pointerMoved(to: nil) }
            }
            await round {
                for index in [0, 3] {
                    await self.play("Select") {
                        await self.click(self.strip.frame(of: self.strip.rows[index]))
                        return window.selection == window.tabs[index].id
                    }
                }
            }
            await round {
                for (source, destination) in [(3, 0), (0, 3)] {
                    await self.play("Reorder", for: 1.2) {
                        let tab = window.tabs[source]
                        await self.drag(from: source, to: destination, over: 1)
                        return window.tabs[destination] === tab
                    }
                }
            }
            await round {
                await self.play("Close several", for: 1.2) {
                    let count = window.tabs.count
                    let point = self.center(of: self.strip.closeFrame(of: self.strip.rows[1]))
                    for _ in 0..<3 {
                        await self.click(at: point)
                        await self.rest(0.3)
                    }
                    return window.tabs.count == count - 3
                }
                await self.play("Tabs grow back", for: 0.8) { self.strip.pointerMoved(to: nil) }
                for _ in 0..<3 {
                    await self.play("Reopen") {
                        let count = window.tabs.count
                        self.settle { self.workspace.reopen(in: window) }
                        return window.tabs.count == count + 1
                    }
                }
            }
            await round {
                await self.play("Pin") {
                    self.workspace.pin(window.tabs[2], in: window)
                    return window.tabs[0].isPinned
                }
                await self.play("Unpin") {
                    self.workspace.pin(window.tabs[0], in: window)
                    return !window.tabs[0].isPinned
                }
            }
            await round {
                await self.play("Split") { self.split(.horizontal) }
                await self.play("Drag divider", for: 1.2) {
                    let tree = window.selectedTab.tree
                    await self.dragDivider(by: -240, over: 1.2)
                    return window.selectedTab.tree != tree
                }
                await self.play("Even") {
                    let tree = window.selectedTab.tree
                    if let divider = self.dividers.first { self.settle { window.selectedTab.even(divider) } }
                    return window.selectedTab.tree != tree
                }
                await self.play("Split") { self.split(.vertical) }
                for _ in 0..<2 {
                    await self.play("Zoom") {
                        let zoomed = window.selectedTab.isZoomed
                        self.settle { window.selectedTab.isZoomed.toggle() }
                        return window.selectedTab.isZoomed != zoomed
                    }
                }
                for _ in 0..<2 {
                    await self.play("Close split") {
                        let count = window.selectedTab.splits.count
                        self.settle { self.workspace.close(in: window) }
                        return window.selectedTab.splits.count == count - 1
                    }
                }
            }
            await round {
                await self.play("Resize window", for: 1.6) { await self.resize(by: -320, over: 1.6) }
            }

            stopwatch.stop()
            var merged: [Moment] = []
            for (moment, _) in moments {
                if let index = merged.firstIndex(where: { $0.name == moment.name }) {
                    merged[index].starts += moment.starts
                    merged[index].frames += moment.frames
                    merged[index].missedFrames += moment.missedFrames
                } else {
                    merged.append(moment)
                }
            }
            for index in merged.indices {
                let work = moments.filter { $0.moment.name == merged[index].name }.flatMap(\.work).sorted()
                merged[index].maximumWork = (work.last ?? 0) * 1e3
                merged[index].p95Work = work.isEmpty ? 0 : work[min(work.count - 1, Int(Double(work.count) * 0.95))] * 1e3
            }
            return Report(frameInterval: stopwatch.interval * 1e3, moments: merged, failures: failures)
        }

        /// Plays a round of moments that ends where it began, once or for as long as the run was asked to repeat it.
        private func round(_ moments: () async -> Void) async {
            let start = CACurrentMediaTime()
            repeat { await moments() } while CACurrentMediaTime() - start < each
        }

        /// Starts a moment, keeps timing frames until it has had `duration` to play, then rests. The action returns
        /// whether the moment did what it plays, so a run never measures a motion that didn't happen.
        private func play(_ name: String, for duration: Double = 0.6, _ action: () async -> Bool) async {
            let clockTime = clockFormat.string(from: .now)
            FileHandle.standardOutput.write(Data("\(clockTime) \(name)\n".utf8))
            let start = CACurrentMediaTime()
            if !(await action()) { failures.append("\(clockTime) \(name)") }
            let elapsed = CACurrentMediaTime() - start
            if elapsed < duration { await rest(duration - elapsed) }
            let (frames, missed, work) = stopwatch.frames(from: start, to: CACurrentMediaTime())
            moments.append((Moment(name: name, starts: [clockTime], frames: frames, missedFrames: missed, maximumWork: 0,
                                   p95Work: 0), work))
            await rest(0.5)
        }

        private func rest(_ seconds: Double) async {
            try? await Task.sleep(for: .seconds(seconds))
        }

        private func play(_ name: String, for duration: Double = 0.6, _ action: () async -> Void) async {
            await play(name, for: duration) { await action(); return true }
        }

        private func newTab() -> Bool {
            let count = window.tabs.count
            workspace.newTab(in: window)
            return window.tabs.count == count + 1
        }

        private func split(_ axis: SplitTree.Axis) -> Bool {
            let count = window.selectedTab.splits.count
            settle { workspace.split(window, on: axis) }
            return window.selectedTab.splits.count == count + 1
        }

        /// Animates a change to the splits on the springs the menus use.
        private func settle(_ change: () -> Void) {
            withAnimation(Motion.animation(Motion.settle), change)
        }

        // MARK: The pointer

        private func center(of frame: CGRect) -> CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

        private func click(_ frame: CGRect) async { await click(at: center(of: frame)) }

        private func click(at point: CGPoint) async {
            send(.leftMouseDown, at: point)
            await stopwatch.nextFrame()
            send(.leftMouseUp, at: point)
        }

        /// Presses a tab and drags it to another's place, a step on each frame.
        private func drag(from source: Int, to destination: Int, over duration: Double) async {
            let start = center(of: strip.frame(of: strip.rows[source]))
            let end = center(of: strip.frame(of: strip.rows[destination]))
            send(.leftMouseDown, at: start)
            await follow(over: duration) { progress in
                self.send(.leftMouseDragged, at: CGPoint(x: start.x + (end.x - start.x) * progress, y: start.y))
            }
            send(.leftMouseUp, at: end)
        }

        private var eventNumber = 0
        /// The view a press went to, which takes the drags and release that follow it, as the window would send them.
        private var pressed: NSView?

        /// Hands a pointer event to the view under it, at a point in the strip's coordinates, which run down from the
        /// window's top-left. The run starts from a shell and never takes focus from the person at the Mac, so its window
        /// isn't key, and a window that isn't key keeps some presses for itself. The view gets them directly instead.
        private func send(_ type: NSEvent.EventType, at point: CGPoint) {
            eventNumber += 1
            let location = CGPoint(x: point.x, y: nsWindow.frame.height - point.y)
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: nsWindow.windowNumber, context: nil,
                                                 eventNumber: eventNumber, clickCount: 1,
                                                 pressure: type == .leftMouseUp ? 0 : 1) else { return }
            switch type {
            case .leftMouseDown:
                pressed = nsWindow.contentView?.superview?.hitTest(location)
                pressed?.mouseDown(with: event)
            case .leftMouseDragged:
                pressed?.mouseDragged(with: event)
            default:
                pressed?.mouseUp(with: event)
                pressed = nil
            }
        }

        // MARK: Dividers and the window

        private var dividers: [SplitTree.Divider] {
            guard let bounds = nsWindow.contentView?.bounds else { return [] }
            return Array(window.selectedTab.tree.frames(in: bounds, spacing: SplitsView.spacing).dividers.keys)
        }

        /// Drags the tab's divider by `distance`, a step on each frame, as its drag does. SwiftUI's gestures don't follow
        /// events sent to the window, so the run moves the divider the way the gesture does.
        private func dragDivider(by distance: CGFloat, over duration: Double) async {
            let tab = window.selectedTab
            guard let bounds = nsWindow.contentView?.bounds, let divider = dividers.first else { return }
            let start = tab.tree
            await follow(over: duration) { progress in
                tab.resize(divider, from: start, by: distance * progress, in: bounds,
                           spacing: SplitsView.spacing, minimum: SplitsView.minimum(on: divider.axis),
                           snap: SplitsView.snap)
            }
        }

        /// Narrows the window by `distance` and widens it back, a step on each frame, as dragging its edge does.
        private func resize(by distance: CGFloat, over duration: Double) async {
            let frame = nsWindow.frame
            await follow(over: duration) { progress in
                var next = frame
                next.size.width += distance * (1 - abs(1 - 2 * progress))
                self.nsWindow.setFrame(next, display: true)
            }
            nsWindow.setFrame(frame, display: true)
        }

        /// Calls `step` once a display frame with how far through `duration` it is.
        private func follow(over duration: Double, _ step: (Double) -> Void) async {
            let start = CACurrentMediaTime()
            while true {
                let progress = min(1, (CACurrentMediaTime() - start) / duration)
                step(progress)
                if progress >= 1 { return }
                await stopwatch.nextFrame()
            }
        }
    }

    /// The display's frames, from a display link on the window, and the work the main thread does between its sleeps.
    @MainActor private final class Stopwatch: NSObject {
        private var link: CADisplayLink?
        private var observer: CFRunLoopObserver?
        /// Each frame's display time.
        private var frames: [Double] = []
        /// Each time the main thread woke, until it slept again, with the processor time it used meanwhile.
        private var work: [(start: Double, end: Double, used: Double)] = []
        private var awake: (time: Double, used: Double)?
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private(set) var interval: Double = 0

        func start(on window: NSWindow) {
            let observer = CFRunLoopObserverCreateWithHandler(
                nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0
            ) { [weak self] _, activity in
                MainActor.assumeIsolated { self?.observe(activity) }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            self.observer = observer
            awake = (CACurrentMediaTime(), Self.used())
            let link = window.contentView!.displayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        func stop() {
            link?.invalidate()
            link = nil
            if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
            observer = nil
        }

        func nextFrame() async {
            await withCheckedContinuation { waiters.append($0) }
        }

        private func observe(_ activity: CFRunLoopActivity) {
            let now = CACurrentMediaTime(), used = Self.used()
            if activity == .afterWaiting {
                awake = (now, used)
            } else if let start = awake {
                work.append((start.time, now, used - start.used))
                awake = nil
            }
        }

        /// The processor time the calling thread has used, in seconds.
        private static func used() -> Double {
            Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9
        }

        @objc private func tick(_ link: CADisplayLink) {
            frames.append(link.timestamp)
            interval = link.duration
            let waiting = waiters
            waiters = []
            for waiter in waiting { waiter.resume() }
        }

        /// The frames between two times, the frames the display showed twice among them, and the main thread's work in
        /// each, in seconds.
        func frames(from start: Double, to end: Double) -> (count: Int, missed: Int, work: [Double]) {
            let times = frames.filter { $0 >= start && $0 <= end }
            var missed = 0
            var perFrame: [Double] = []
            // The wakes are in order, so each frame's search starts from the first wake that ends after it begins.
            var first = 0, last = work.count
            while first < last {
                let middle = (first + last) / 2
                if work[middle].end <= start { first = middle + 1 } else { last = middle }
            }
            for (from, to) in zip(times, times.dropFirst()) {
                if interval > 0 { missed += max(0, Int(((to - from) / interval).rounded()) - 1) }
                while first < work.count, work[first].end <= from { first += 1 }
                var used = 0.0
                // A wake that spans a frame boundary counts toward each frame by the share of it that frame holds.
                for span in work[first...] {
                    if span.start >= to { break }
                    let overlap = min(span.end, to) - max(span.start, from)
                    if overlap > 0 { used += span.used * overlap / max(span.end - span.start, overlap) }
                }
                perFrame.append(used)
            }
            return (times.count, missed, perFrame)
        }
    }
}
