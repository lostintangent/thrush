import AppKit
import Carbon.HIToolbox
import QuartzCore
import Thrush
import ThrushApp
import os

/// The app's benchmark. Launched with `--motion-run` and a file, the app plays every motion in the design at real speed,
/// with a half-second rest after each, times the main thread's work in every display frame, writes what it measured to
/// the file and quits. `--each` and a number of seconds repeats each round of motions for that long.
///
/// `--build` and a folder holding `build.log` and `stream.py` then fills the window with 20 tabs of that build's
/// output, and measures the memory they take, what the app spends while nothing changes, and a build streaming in a tab
/// shown and then hidden. Launched next with `--launch-run` and a file, the app times how long it takes to restore
/// those tabs.
///
/// The run plays in process. It presses, drags and clicks the strip with events sent to the window, types into the
/// terminal that has the keyboard, presses the quick terminal's hotkey with the event the system sends for it, and
/// calls the actions the menus and keys call for the rest, so it needs no permission and never moves the pointer.
/// `scripts/bench-app.sh` plays it on a copy of the app.
@MainActor enum MotionRun {
    /// Starts the run once the app has opened its windows, when the app was launched for one.
    static func installIfRequested() {
        let arguments = CommandLine.arguments
        func value(after name: String) -> String? {
            arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        }
        if let output = value(after: "--launch-run") {
            return measure(writingTo: URL(filePath: output)) { await Launch.measure() }
        }
        guard let output = value(after: "--motion-run") else { return }
        // A hotkey for the quick terminal, for this launch alone, of a key few keyboards have.
        UserDefaults.standard.register(defaults: [QuickTerminal.hotkeyKey: Player.hotkey])
        let each = value(after: "--each").flatMap(Double.init) ?? 0
        let build = value(after: "--build").map { URL(filePath: $0, directoryHint: .isDirectory) }
        measure(writingTo: URL(filePath: output)) { await Player(each: each, build: build).play() }
    }

    /// Once the app has opened its windows, writes what `run` measures to `output` and quits.
    private static func measure(writingTo output: URL, _ run: @escaping @MainActor () async -> some Encodable) {
        NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil,
                                               queue: .main) { _ in
            Task { @MainActor in
                let report = await run()
                do {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    try encoder.encode(report).write(to: output, options: .atomic)
                } catch {
                    FileHandle.standardError.write(Data("The run couldn't write its report: \(error)\n".utf8))
                }
                // Off the main queue, since the app's quit finishes on it while terminate waits.
                RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            }
        }
    }

    /// How long the app took to restore the last run's windows, from the moment its process started. Each step is the
    /// display frame that showed it.
    struct Launch: Encodable {
        var tabs: Int
        /// Until the display showed the window in front.
        var window: Step?
        /// Until its selected tab's terminal was attached, so it takes keys.
        var keys: Step?
        /// Until every tab's terminal was attached with its history replayed.
        var restored: Step?

        /// A wall time, which counts time other processes held the app's cores, and the processor time every thread
        /// of the app used by then, which doesn't. Both are in ms.
        struct Step: Encodable {
            var wall: Double
            var work: Double
        }

        @MainActor static func measure() async -> Launch {
            let workspace = Workspace.shared
            let tabs = workspace.windows.flatMap { $0.tabs }
            let clients = tabs.flatMap { $0.splits.values }.compactMap { split -> TerminalClient? in
                if case .terminal(let client) = split.content { client } else { nil }
            }
            var launch = Launch(tabs: tabs.count)
            guard let window = workspace.front ?? workspace.windows.first,
                  let nsWindow = workspace.controller(of: window)?.window,
                  case .terminal(let selected) = window.selectedTab.focused.content else { return launch }
            let started = processStart()
            let stopwatch = Stopwatch()
            stopwatch.start(on: nsWindow)
            while launch.restored == nil, Date.now.timeIntervalSince1970 - started < 10 {
                await stopwatch.nextFrame()
                let step = Step(wall: (Date.now.timeIntervalSince1970 - started) * 1e3,
                                work: Stopwatch.processUsed() * 1e3)
                if launch.window == nil { launch.window = step }
                if launch.keys == nil, selected.status == .connected { launch.keys = step }
                if clients.allSatisfy({ $0.status == .connected }) { launch.restored = step }
            }
            stopwatch.stop()
            return launch
        }

        /// When the app's process started, in seconds since 1970.
        private static func processStart() -> Double {
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.size
            var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
            sysctl(&name, 4, &info, &size, nil, 0)
            let start = info.kp_proc.p_starttime
            return Double(start.tv_sec) + Double(start.tv_usec) / 1e6
        }
    }

    struct Report: Encodable {
        /// The display's frame interval while the run played, in milliseconds.
        var frameInterval: Double
        var moments: [Moment]
        /// What 20 tabs of a build's output cost, when the run was given one.
        var build: Build?
        /// The moments that didn't do what they play, whose frames measured something else.
        var failures: [String]
    }

    /// What the app and its server spend on 20 tabs of a build's output, each holding its full history.
    struct Build: Encodable {
        var tabs: Int
        var columns: Int
        /// The memory the app and its server take, as Activity Monitor counts it, in MiB.
        var appMemory: Double
        var serverMemory: Double
        /// Over five seconds with nothing changing, the app's processor time each second in milliseconds, and the
        /// times its main thread woke. The app rests first as the last tab left it, which blinks its cursor while the
        /// app is active, then with nothing taking typing.
        var idleWork: Double
        var idleWakes: Int
        var idleBlinks: Bool
        var steadyWork: Double
        var steadyWakes: Int
        /// The app's processor time each second, in milliseconds, while a tab streams the build, then while another
        /// tab is shown over it.
        var shownStream: Double
        var hiddenStream: Double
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
        /// The main thread's work in each frame, as the processor time it used. Processor time leaves out the time
        /// other processes took the core, which wall time would count.
        var work: Spread
        /// The time the main thread was awake in each frame, which counts the time other processes took its core.
        var awake: Spread
        /// The processor time the app's other threads used in each frame, such as its clients' readers.
        var otherThreads: Spread
    }

    /// The most and the 95th percentile of a time per frame, in milliseconds.
    struct Spread: Encodable {
        var p95: Double
        var maximum: Double

        init(_ seconds: [Double]) {
            let sorted = seconds.sorted()
            maximum = (sorted.last ?? 0) * 1e3
            p95 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))] * 1e3
        }
    }

    /// Plays the design's moments in rounds that each end where they began, and times each frame.
    @MainActor private final class Player {
        private let each: Double
        private let build: URL?
        private let stopwatch = Stopwatch()
        private var moments: [(name: String, start: String, frames: [Stopwatch.Frame])] = []
        /// The moments that didn't do what they play, by start and name.
        private var failures: [String] = []
        private let workspace = Workspace.shared
        /// Marks each moment for a profiler, such as Instruments' Points of Interest.
        private let signposter = OSSignposter(subsystem: "dev.thrush.desktop", category: .pointsOfInterest)
        private var window: Window!
        private var nsWindow: NSWindow!
        private var strip: StripMotion!
        private let clockFormat = {
            let format = ISO8601DateFormatter()
            format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            format.timeZone = .current
            return format
        }()

        init(each: Double, build: URL?) {
            self.each = each
            self.build = build
        }

        func play() async -> Report {
            // The app settles first, and makes its palette ahead of time once it has been quiet for a second.
            await rest(2)
            guard let window = workspace.front ?? workspace.windows.first,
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
                    await self.click(self.strip.closeFrame(of: self.strip.slots[count - 1]))
                    return window.tabs.count == count - 1
                }
                await self.play("Tabs grow back", for: 0.8) { self.strip.pointerMoved(to: nil) }
            }
            await round {
                for index in [0, 3] {
                    await self.play("Select") {
                        await self.click(self.strip.frame(of: self.strip.slots[index]))
                        return window.selection == window.tabs[index].id
                    }
                }
            }
            await round {
                await self.play("Type", for: 5) { await self.typeLine() }
            }
            await round {
                await self.play("Palette") {
                    self.palette.toggle()
                    await self.rest(0.2)
                    return self.paletteField != nil
                }
                await self.play("Palette typing") {
                    guard let field = self.paletteField else { return false }
                    for (character, code) in [("s", UInt16(1)), ("p", 35)] {
                        self.press(field, character, code: code)
                        await self.rest(0.1)
                    }
                    return field.string == "sp"
                }
                await self.play("Palette closes") { await self.closePalette() }
                // Open again, warm, and time each letter on its own, since the first changes every row and the second
                // only narrows them.
                await self.play("Palette reopens") {
                    self.palette.toggle()
                    await self.rest(0.2)
                    return self.paletteField != nil
                }
                let letters = [("Palette first letter", "s", UInt16(1)), ("Palette second letter", "p", 35)]
                for (name, character, code) in letters {
                    await self.play(name) {
                        guard let field = self.paletteField else { return false }
                        let typed = field.string + character
                        self.press(field, character, code: code)
                        await self.rest(0.1)
                        return field.string == typed
                    }
                }
                await self.play("Palette closes") { await self.closePalette() }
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
                    let point = self.center(of: self.strip.closeFrame(of: self.strip.slots[1]))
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
                        self.workspace.reopen(in: window)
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
                    if let divider = self.dividers.first { window.selectedTab.even(divider) }
                    return window.selectedTab.tree != tree
                }
                await self.play("Split") { self.split(.vertical) }
                await self.play("Drag corner", for: 1.2) {
                    let tree = window.selectedTab.tree
                    await self.dragCorner(by: CGSize(width: 160, height: -120), over: 1.2)
                    return window.selectedTab.tree != tree
                }
                // Each move twice, so the tab ends as it began: the bottom of the stack onto its top, then onto the
                // bottom of the split beside the stack.
                for _ in 0..<2 {
                    await self.play("Move within column") {
                        let stack = self.stack
                        return self.move(stack.splits[1], onto: stack.splits[0], at: .up)
                    }
                }
                for _ in 0..<2 {
                    await self.play("Move across columns") {
                        let stack = self.stack
                        return self.move(stack.splits[1], onto: stack.beside, at: .down)
                    }
                }
                for _ in 0..<2 {
                    await self.play("Maximize") {
                        let maximized = window.selectedTab.isMaximized
                        window.selectedTab.isMaximized.toggle()
                        return window.selectedTab.isMaximized != maximized
                    }
                }
                for _ in 0..<2 {
                    await self.play("Close split") {
                        let count = window.selectedTab.splits.count
                        self.workspace.close(in: window)
                        return window.selectedTab.splits.count == count - 1
                    }
                }
            }
            await round {
                await self.play("Resize window", for: 1.6) { await self.resize(by: -320, over: 1.6) }
            }
            // The quick terminal comes last, since its sheet has the keyboard while it shows. The launch made the sheet
            // and started its terminal, so the first summon orders the sheet in for the first time.
            await play("First summon", for: 0.8) { await self.pressHotkey(summoning: true) }
            await play("Dismiss") { await self.pressHotkey(summoning: false) }
            await round {
                await self.play("Summon", for: 0.8) { await self.pressHotkey(summoning: true) }
                await self.play("Dismiss") { await self.pressHotkey(summoning: false) }
            }

            stopwatch.stop()
            MotionCheck.finish()
            var names: [String] = []
            for moment in moments where !names.contains(moment.name) { names.append(moment.name) }
            let merged = names.map { name in
                let plays = moments.filter { $0.name == name }
                let frames = plays.flatMap(\.frames)
                return Moment(name: name, starts: plays.map(\.start), frames: frames.count + plays.count,
                              missedFrames: frames.map(\.missed).reduce(0, +), work: Spread(frames.map(\.work)),
                              awake: Spread(frames.map(\.awake)), otherThreads: Spread(frames.map(\.otherThreads)))
            }
            var build: Build?
            if let folder = self.build { build = await play(build: folder) }
            return Report(frameInterval: stopwatch.interval * 1e3, moments: merged, build: build, failures: failures)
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
            let interval = signposter.beginInterval("Moment", id: signposter.makeSignpostID(), "\(name)")
            let start = CACurrentMediaTime()
            MotionCheck.begin(name, in: nsWindow, strip: strip) {
                self.workspace.controller(of: self.window)?.motion(of: self.window.selectedTab)
            }
            MotionCheck.input()
            if !(await action()) { failures.append("\(clockTime) \(name)") }
            let elapsed = CACurrentMediaTime() - start
            if elapsed < duration { await rest(duration - elapsed) }
            moments.append((name, clockTime, stopwatch.frames(from: start, to: CACurrentMediaTime())))
            signposter.endInterval("Moment", interval)
            await rest(0.5)
            MotionCheck.end()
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
            workspace.split(window, on: axis)
            return window.selectedTab.splits.count == count + 1
        }

        /// The quick terminal's hotkey for the run, as Settings saves one: F20 with every modifier.
        static let hotkey = "90 ⌃⌥⇧⌘F20"

        /// Presses the quick terminal's hotkey, with the event the system puts on the app's queue when someone presses
        /// it in any app, and returns whether the sheet came and took the keyboard in the next frame, or was gone once
        /// it had its time.
        private func pressHotkey(summoning: Bool) async -> Bool {
            var event: EventRef?
            CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), GetCurrentEventTime(),
                        EventAttributes(kEventAttributeNone), &event)
            guard let event else { return false }
            // The app's one hotkey, which it registers as "Thsh" 1.
            var id = EventHotKeyID(signature: 0x5468_7368, id: 1)
            SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              MemoryLayout<EventHotKeyID>.size, &id)
            MotionCheck.input()
            PostEventToQueue(GetMainEventQueue(), event, EventPriority(kEventPriorityStandard))
            ReleaseEvent(event)
            guard summoning else {
                await rest(0.55)
                return QuickTerminal.shared.window?.isVisible == false
            }
            await stopwatch.nextFrame()
            await stopwatch.nextFrame()
            return QuickTerminal.shared.window.map { $0.isVisible && $0.isKeyWindow } ?? false
        }

        // MARK: A build's output

        /// Opens tabs until there are 20, sizes the window to 80 columns and has each tab's terminal print the build's
        /// log, which fills its history. Once the app is quiet it measures their memory, five seconds of nothing
        /// changing, and the build streaming in a tab while it's shown and then hidden.
        private func play(build folder: URL) async -> Build? {
            func fail(_ reason: String) -> Build? {
                failures.append("\(clockFormat.string(from: .now)) \(reason)")
                return nil
            }
            func path(_ name: String) -> String { folder.appending(path: name).path(percentEncoded: false) }
            while window.tabs.count < 20 {
                _ = newTab()
                await rest(0.2)
            }
            guard await fit(columns: 80) else { return fail("The window didn't fit 80 columns") }
            for (index, tab) in window.tabs.enumerated() {
                guard await type("cat '\(path("build.log"))'; touch '\(path("\(index).done"))'", in: tab) else {
                    return fail("Tab \(index + 1) didn't take the build's command")
                }
            }
            let deadline = CACurrentMediaTime() + 60
            while window.tabs.indices.contains(where: { !FileManager.default.fileExists(atPath: path("\($0).done")) }) {
                guard CACurrentMediaTime() < deadline else { return fail("The tabs didn't finish printing the build") }
                await rest(0.25)
            }
            // The app is quiet once its clients have taken the last of the output.
            while CACurrentMediaTime() < deadline, await processorTime(over: 0.5) > 50 {}

            let server = (try? Data(contentsOf: Server.file)).flatMap { try? JSONDecoder().decode(Server.Address.self, from: $0) }
            guard let appMemory = Self.footprint(of: getpid()),
                  let serverMemory = server.flatMap({ Self.footprint(of: $0.process) }) else {
                return fail("The run couldn't read the memory the app and its server take")
            }
            // A cursor that takes typing blinks while the app is active, so the app rests as the last tab left it,
            // then with nothing taking typing.
            let idleBlinks = NSApp.isActive && nsWindow.isKeyWindow && nsWindow.firstResponder is NSTextInputClient
            let (idleWork, idleWakes) = await measureRest()
            nsWindow.makeFirstResponder(nil)
            let (steadyWork, steadyWakes) = await measureRest()

            let streaming = window.tabs[0]
            guard case .terminal(let client) = streaming.focused.content,
                  await type("python3 '\(path("stream.py"))' '\(path("build.log"))'", in: streaming) else {
                return fail("The first tab didn't take the stream's command")
            }
            await rest(1)
            let shownStream = await processorTime(over: 5)
            window.selection = window.tabs[1].id
            await rest(1)
            let hiddenStream = await processorTime(over: 5)
            guard client.program != nil else { return fail("The build didn't stream for the whole measure") }
            guard let input = await keyboard(of: streaming) else { return fail("The stream's tab didn't take Control-C") }
            press(input, "\u{3}", ignoringModifiers: "c", code: 8, flags: .control)
            for _ in 0..<50 where client.program != nil { await rest(0.1) }
            guard client.program == nil else { return fail("The stream didn't end at Control-C") }
            return Build(tabs: window.tabs.count, columns: client.size?.columns ?? 0, appMemory: appMemory,
                         serverMemory: serverMemory, idleWork: idleWork, idleWakes: idleWakes, idleBlinks: idleBlinks,
                         steadyWork: steadyWork, steadyWakes: steadyWakes,
                         shownStream: shownStream, hiddenStream: hiddenStream)
        }

        /// Sizes the window so its terminals are `columns` wide, from the width of a column it measures.
        private func fit(columns: Int) async -> Bool {
            guard case .terminal(let client) = window.selectedTab.focused.content else { return false }
            func measure(at width: CGFloat) async -> Int? {
                var frame = nsWindow.frame
                frame.size.width = width
                nsWindow.setFrame(frame, display: true)
                await rest(0.5)
                return client.size?.columns
            }
            let start = nsWindow.frame.width
            guard let wide = await measure(at: start), let narrow = await measure(at: start - 200), wide > narrow else {
                return false
            }
            let column = 200 / CGFloat(wide - narrow)
            var width = start - 200 + (CGFloat(columns - narrow) + 0.5) * column
            for _ in 0..<4 {
                guard let measured = await measure(at: width) else { return false }
                if measured == columns { return true }
                width += CGFloat(columns - measured) * column
            }
            return false
        }

        /// Types a command into a tab's terminal and presses Return, as a person would.
        private func type(_ command: String, in tab: Tab) async -> Bool {
            guard let input = await keyboard(of: tab) else { return false }
            input.insertText(command, replacementRange: NSRange(location: NSNotFound, length: 0))
            press(input, "\r", code: 36)
            return true
        }

        /// Types a line at the selected terminal's prompt a key at a time, at a quick typist's pace, then clears it
        /// with Control-U. It plays only if the terminal shows the line.
        private func typeLine() async -> Bool {
            let line = "the quick brown fox jumps over the lazy dog"
            guard let input = await keyboard(of: window.selectedTab) else { return false }
            for character in line {
                press(input, String(character), code: Self.keyCodes[character] ?? 0)
                await rest(.random(in: 0.06...0.14))
            }
            let shown = (input as? NSView)?.accessibilityValue() as? String
            press(input, "\u{15}", ignoringModifiers: "u", code: 32, flags: .control)
            return shown?.contains(line) == true
        }

        /// The keys on a U.S. keyboard that type the line.
        private static let keyCodes: [Character: UInt16] = [
            "a": 0, "b": 11, "c": 8, "d": 2, "e": 14, "f": 3, "g": 5, "h": 4, "i": 34, "j": 38, "k": 40, "l": 37,
            "m": 46, "n": 45, "o": 31, "p": 35, "q": 12, "r": 15, "s": 1, "t": 17, "u": 32, "v": 9, "w": 13, "x": 7,
            "y": 16, "z": 6, " ": 49,
        ]

        /// Shows a tab, and returns its terminal once that has the keyboard and is attached.
        private func keyboard(of tab: Tab) async -> (NSResponder & NSTextInputClient)? {
            guard case .terminal(let client) = tab.focused.content else { return nil }
            let previous = window.selection == tab.id ? nil : nsWindow.firstResponder
            window.selection = tab.id
            for _ in 0..<100 {
                if let input = nsWindow.firstResponder as? NSResponder & NSTextInputClient, input !== previous,
                   client.status == .connected {
                    return input
                }
                await rest(0.05)
            }
            return nil
        }

        /// Hands a key press to the terminal directly, as the pointer's events go to their view.
        private var palette: Palette { workspace.controller(of: window)!.palette }

        /// Closes the palette with Esc, and returns whether it closed.
        private func closePalette() async -> Bool {
            guard let field = paletteField else { return false }
            press(field, "\u{1B}", code: 53)
            await rest(0.2)
            return paletteField == nil
        }

        /// The command palette's field, while it has the keyboard.
        private var paletteField: NSTextView? {
            guard palette.isOpen, palette.hasKeyboard else { return nil }
            return nsWindow.firstResponder as? NSTextView
        }

        private func press(_ input: NSResponder, _ characters: String, ignoringModifiers: String? = nil, code: UInt16,
                           flags: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: nsWindow.windowNumber, context: nil,
                                               characters: characters,
                                               charactersIgnoringModifiers: ignoringModifiers ?? characters,
                                               isARepeat: false, keyCode: code) else { return }
            MotionCheck.input()
            input.keyDown(with: event)
        }

        /// Five seconds at rest, from once the main thread sleeps through a quarter second, so the last frames have
        /// drawn: the processor time the whole app uses each second, in milliseconds, and how often its main thread
        /// woke.
        private func measureRest() async -> (work: Double, wakes: Int) {
            let deadline = CACurrentMediaTime() + 5
            var start = CACurrentMediaTime()
            repeat {
                start = CACurrentMediaTime()
                await rest(0.25)
            } while CACurrentMediaTime() < deadline && stopwatch.wakes(from: start, to: CACurrentMediaTime()) > 0
            start = CACurrentMediaTime()
            let work = await processorTime(over: 5)
            return (work, stopwatch.wakes(from: start, to: CACurrentMediaTime()))
        }

        /// The processor time the whole app uses each second over `seconds`, in milliseconds.
        private func processorTime(over seconds: Double) async -> Double {
            let used = Stopwatch.processUsed()
            await rest(seconds)
            return (Stopwatch.processUsed() - used) * 1e3 / seconds
        }

        /// A process's memory as Activity Monitor counts it, its physical footprint, in MiB.
        private static func footprint(of process: pid_t) -> Double? {
            var usage = rusage_info_v4()
            let result = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(process, RUSAGE_INFO_V4, $0) }
            }
            return result == 0 ? Double(usage.ri_phys_footprint) / 1_048_576 : nil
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
            let start = center(of: strip.frame(of: strip.slots[source]))
            let end = center(of: strip.frame(of: strip.slots[destination]))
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
        /// window's top-left. The run starts from a terminal and never takes focus from the person at the Mac, so its
        /// window isn't key, and a window that isn't key keeps some presses for itself. The view gets them directly
        /// instead.
        private func send(_ type: NSEvent.EventType, at point: CGPoint) {
            eventNumber += 1
            let location = CGPoint(x: point.x, y: nsWindow.frame.height - point.y)
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: nsWindow.windowNumber, context: nil,
                                                 eventNumber: eventNumber, clickCount: 1,
                                                 pressure: type == .leftMouseUp ? 0 : 1) else { return }
            MotionCheck.input()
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

        private var frames: SplitTree.Frames {
            let bounds = nsWindow.contentView?.bounds ?? .zero
            return window.selectedTab.tree.frames(in: bounds, spacing: SplitsView.spacing)
        }

        private var dividers: [SplitTree.Divider] { Array(frames.dividers.keys) }

        /// The tab's two stacked splits, top first, and the split the height of the tab beside them, which is how the
        /// split round leaves its three.
        private var stack: (splits: [UUID], beside: UUID) {
            let splits = frames.splits.sorted { $0.value.minY < $1.value.minY }
            let beside = splits.max { $0.value.height < $1.value.height }!.key
            return (splits.map(\.key).filter { $0 != beside }, beside)
        }

        /// Moves a split onto a target's edge, as dropping it there does. SwiftUI's gestures don't follow events sent to
        /// the window, so the run lands the drop past the lift and the slab.
        private func move(_ id: UUID, onto target: UUID, at edge: SplitTree.Direction) -> Bool {
            let tree = window.selectedTab.tree
            window.selectedTab.move(id, onto: target, at: edge)
            return window.selectedTab.tree != tree
        }

        /// Drags the tab's divider by `distance`, a step on each frame, as its drag does. SwiftUI's gestures don't follow
        /// events sent to the window, so the run moves the divider the way the gesture does.
        private func dragDivider(by distance: CGFloat, over duration: Double) async {
            guard let divider = dividers.first else { return }
            await drag([divider], by: CGSize(width: distance, height: distance), over: duration)
        }

        /// Drags where the tab's dividers meet by `translation`, as the corner's drag does.
        private func dragCorner(by translation: CGSize, over duration: Double) async {
            guard let corner = frames.corners.keys.first else { return }
            await drag(corner.dividers, by: translation, over: duration)
        }

        private func drag(_ dividers: [SplitTree.Divider], by translation: CGSize, over duration: Double) async {
            let tab = window.selectedTab
            guard let bounds = nsWindow.contentView?.bounds else { return }
            let start = tab.tree
            tab.isResizing = true
            defer { tab.isResizing = false }
            await follow(over: duration) { progress in
                tab.resize(dividers, from: start,
                           by: CGSize(width: translation.width * progress, height: translation.height * progress),
                           in: bounds, spacing: SplitsView.spacing, minimum: SplitsView.minimum,
                           covered: StripMotion.height, snap: SplitsView.snap)
            }
        }

        /// Narrows the window by `distance` and widens it back, a step on each frame, inside a live resize as dragging its
        /// edge makes one.
        private func resize(by distance: CGFloat, over duration: Double) async {
            let frame = nsWindow.frame
            // Only the window server starts a live resize, from a drag on the window's edge, so the run asks the window
            // directly. The window and every view in it then hear it start and end as they do for a drag.
            let start = Selector(("_startLiveResize")), end = Selector(("_endLiveResize"))
            if nsWindow.responds(to: start) { nsWindow.perform(start) }
            await follow(over: duration) { progress in
                var next = frame
                next.size.width += distance * (1 - abs(1 - 2 * progress))
                self.nsWindow.setFrame(next, display: true)
            }
            nsWindow.setFrame(frame, display: true)
            if nsWindow.responds(to: end) { nsWindow.perform(end) }
        }

        /// Calls `step` once a display frame with how far through `duration` it is.
        private func follow(over duration: Double, _ step: (Double) -> Void) async {
            let start = CACurrentMediaTime()
            while true {
                let progress = min(1, (CACurrentMediaTime() - start) / duration)
                MotionCheck.input()
                step(progress)
                if progress >= 1 { return }
                await stopwatch.nextFrame()
            }
        }
    }

    /// The display's frames, from a display link on the window, and the work the main thread does between its sleeps.
    @MainActor private final class Stopwatch: NSObject {
        private var link: CADisplayLink?
        /// Each frame's display time, with the processor time the whole app had used when the display link fired.
        private var ticks: [(time: Double, process: Double)] = []
        /// Each time the main thread woke, until it slept again, with the processor time it used meanwhile.
        private var work: [(start: Double, end: Double, used: Double)] = []
        private var awake: (time: Double, used: Double)?
        /// When the frame the run loop is drawing began, until it's noted.
        private var drawing: Double?

        /// One display frame: how many the display showed twice before the next, the main thread's processor and
        /// awake time, and the processor time of the app's other threads, all in seconds.
        struct Frame {
            var missed: Int
            var work: Double
            var awake: Double
            var otherThreads: Double
        }
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private(set) var interval: Double = 0

        func start(on window: NSWindow) {
            let observer = CFRunLoopObserverCreateWithHandler(
                nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0
            ) { [weak self] _, activity in
                MainActor.assumeIsolated { self?.observe(activity) }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            // A frame is noted once the run loop has drawn it, after AppKit and SwiftUI have laid out and committed
            // what its tick changed, since SwiftUI lays out a change made between frames only in the next one.
            let drawn = CFRunLoopObserverCreateWithHandler(
                nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max
            ) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let time = self?.drawing else { return }
                    self?.drawing = nil
                    MotionCheck.sample(at: time)
                }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), drawn, .commonModes)
            awake = (CACurrentMediaTime(), Self.used())
            let link = window.contentView!.displayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        /// Stops the display frames. The main thread's wakes are still counted.
        func stop() {
            link?.invalidate()
            link = nil
        }

        func nextFrame() async {
            await withCheckedContinuation { waiters.append($0) }
        }

        /// How many times the main thread woke between two times.
        func wakes(from start: Double, to end: Double) -> Int {
            work.count(where: { $0.start >= start && $0.start < end })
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

        /// The processor time every thread of the app has used, in seconds.
        static func processUsed() -> Double {
            Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e9
        }

        @objc private func tick(_ link: CADisplayLink) {
            ticks.append((link.timestamp, Self.processUsed()))
            interval = link.duration
            if let time = drawing { MotionCheck.sample(at: time) }
            drawing = CACurrentMediaTime()
            let waiting = waiters
            waiters = []
            for waiter in waiting { waiter.resume() }
        }

        /// The frames between two times, starting with the frame that holds the start, since a moment's first change
        /// lands before the next tick. A wake that spans a frame boundary counts toward each frame by the share of it
        /// that frame holds. The other threads' time runs from one tick to the next, since the display link fires on
        /// the main thread, when it's free.
        func frames(from start: Double, to end: Double) -> [Frame] {
            let ticks = ticks[(ticks.lastIndex { $0.time <= start } ?? 0)...].prefix { $0.time <= end }
            guard let begin = ticks.first?.time else { return [] }
            // The wakes are in order, so each frame's search starts from the first wake that ends after it begins.
            var first = 0, last = work.count
            while first < last {
                let middle = (first + last) / 2
                if work[middle].end <= begin { first = middle + 1 } else { last = middle }
            }
            var frames: [Frame] = []
            for (from, to) in zip(ticks, ticks.dropFirst()) {
                let missed = interval > 0 ? max(0, Int(((to.time - from.time) / interval).rounded()) - 1) : 0
                while first < work.count, work[first].end <= from.time { first += 1 }
                var used = 0.0, awake = 0.0
                for span in work[first...] {
                    if span.start >= to.time { break }
                    let overlap = min(span.end, to.time) - max(span.start, from.time)
                    if overlap > 0 {
                        used += span.used * overlap / max(span.end - span.start, overlap)
                        awake += overlap
                    }
                }
                frames.append(Frame(missed: missed, work: used, awake: awake,
                                    otherThreads: max(0, to.process - from.process - used)))
            }
            return frames
        }
    }
}
