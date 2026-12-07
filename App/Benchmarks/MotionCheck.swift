import AppKit
import MetalKit
import ThrushApp
import WebKit

/// Holds the motions the benchmark plays to what [the design](../../docs/app/design.md) says of them. While a
/// moment plays it notes where every tab, every canvas and the quick terminal's sheet are in each display frame, on
/// the run's own display link, and when the run ends it prints what each rule measured at its worst, with the
/// design's own words beside one that broke.
///
/// It reads only where things are, so it proves how they move and not how they look. Glass, shadows and text need
/// a recording.
@MainActor enum MotionCheck {
    /// Where the strip's tabs and the canvases that show were in one display frame, in points.
    struct Sample {
        var time = 0.0
        /// Each tab's leading edge and width as drawn, by tab.
        var tabs: [UUID: Span] = [:]
        var selection = Span(x: 0, width: 0)
        var capsule = 0.0
        /// Each canvas that shows, from the window's top leading corner, by its view, or by its place in the splits'
        /// motion for the empty canvas a moved split leaves, which no view of its own draws.
        var canvases: [AnyHashable: CGRect] = [:]
        /// The window below the strip, which the canvases share.
        var bounds = CGRect.zero
        /// The quick terminal's sheet while it's on the screen, at any opacity: where it is on the screen and how
        /// opaque.
        var sheet: (frame: CGRect, opacity: Double)?
    }

    struct Span: Equatable {
        var x: Double
        var width: Double
    }

    /// One thing the design says of a motion, and what a measurement of it may be.
    struct Rule: Hashable {
        var name: String
        var unit: String
        var allowed: ClosedRange<Double>
        /// The design's words, which a measurement outside the range breaks.
        var words: String

        static let tabsHold = Rule(name: "tabs moved", unit: "pt", allowed: 0...0.01, words: "Nothing else in the strip moves.")
        static let capsuleHolds = Rule(name: "capsule changed", unit: "pt", allowed: 0...0.01,
                                       words: "the capsule keeps its width and every tab keeps its own")
        static let overshoot = Rule(name: "Settle overshoot", unit: "pt", allowed: 0...0.5, words: "A divider must never overshoot")
        static let underStrip = Rule(name: "grids below the strip", unit: "pt", allowed: 0...0.5,
                                     words: "Starts right under the row")
        /// A divider's own point lies between two canvases.
        static let apart = Rule(name: "canvases apart", unit: "pt", allowed: 0...1.5,
                                words: "they never part, which would show the bare material")
        static let overlap = Rule(name: "canvases overlap", unit: "pt", allowed: 0...0.5, words: "Two canvases never overlap")
        static let between = Rule(name: "frames in between", unit: "frames", allowed: 0...0,
                                  words: "With Reduce Motion nothing travels")
        static let responds = Rule(name: "changed in frame", unit: "frames", allowed: 0...1,
                                   words: "A key, click or shortcut changes the screen in the next frame")

        // The design's springs, by its own numbers and not the app's.
        static let slide = spring("Slide", 0.35, words: "Slide | 0.35 s | 0.15")
        static let glide = spring("Glide", 0.25, words: "Glide | 0.25 s | 0.10")
        static let settle = spring("Settle", 0.30, words: "Settle, at 0.30 s with no bounce")
        static let away = spring("0.2 s slide", 0.2, words: "It slides back up and fades in 0.2 s")

        /// A spring with no more bounce than the design's brings everything within half a point of its place in
        /// more than half its duration and less than twice it. Less is a jump, and more is another spring.
        private static func spring(_ name: String, _ duration: Double, words: String) -> Rule {
            Rule(name: "\(name) settled in", unit: "s", allowed: duration / 2...duration * 2, words: words)
        }
    }

    /// The values a rule follows through a moment, by what each belongs to, with the time of each frame.
    typealias Track = [(time: Double, values: [String: Double])]

    // MARK: What each moment must keep

    /// What the design's rules measure over one play of a moment, with the times the run sent its inputs. A value is
    /// nil when the play couldn't measure it.
    static func measure(_ moment: String, _ samples: [Sample], inputs: [Double] = [],
                        reducesMotion: Bool) -> [(rule: Rule, value: Double?)] {
        let tabs: Track = samples.map { sample in
            (sample.time, sample.tabs.reduce(into: [:]) { $0["\($1.key) x"] = $1.value.x; $0["\($1.key) width"] = $1.value.width })
        }
        let selection: Track = samples.map { ($0.time, ["x": $0.selection.x, "width": $0.selection.width]) }
        // A canvas that shows nowhere it showed the frame before, as a moved split's does where it lands, starts again.
        var comings: [AnyHashable: Int] = [:], shown: [AnyHashable: CGRect] = [:]
        let edges: Track = samples.map { sample in
            for (view, frame) in sample.canvases where shown[view]?.intersects(frame) != true {
                comings[view, default: -1] += 1
            }
            shown = sample.canvases
            return (sample.time, sample.canvases.reduce(into: [:]) { values, canvas in
                let (id, frame) = ("\(canvas.key.hashValue) \(comings[canvas.key]!)", canvas.value)
                values["\(id) left"] = frame.minX
                values["\(id) right"] = frame.maxX
                values["\(id) top"] = frame.minY
                values["\(id) bottom"] = frame.maxY
            })
        }
        var found: [(Rule, Double?)] = []
        // How far up the screen the sheet is, which everything in it slides with.
        let sheet: Track = samples.map { ($0.time, $0.sheet.map { ["sheet y": $0.frame.minY] } ?? [:]) }
        // Tabs grow back once the pointer has been gone a moment, so only the others answer at once. A sheet with no
        // opacity shows nothing yet.
        let everything: Track = samples.indices.map { index in
            let sample = samples[index]
            var shared = ["selection x": sample.selection.x, "selection width": sample.selection.width, "capsule": sample.capsule]
            if let sheet = sample.sheet, sheet.opacity > 0 {
                shared["sheet y"] = sheet.frame.minY
                shared["sheet opacity"] = sheet.opacity
            }
            return (sample.time, tabs[index].values.merging(edges[index].values) { $1 }.merging(shared) { $1 })
        }
        if moment != "Tabs grow back", let frame = response(everything, inputs: inputs) {
            found.append((.responds, frame))
        }
        /// A motion that rides a spring settles on it, and with Reduce Motion it has no frame on the way.
        func rides(_ spring: Rule, _ track: Track) {
            found.append(reducesMotion ? (.between, between(track)) : (spring, settling(track)))
        }
        switch moment {
        case "Select":
            found.append((.tabsHold, travel(tabs)))
            rides(.glide, selection)
        case "Close several":
            found.append((.capsuleHolds, travel(samples.map { ($0.time, ["capsule": $0.capsule]) })))
        case "New Tab", "Close", "Reopen", "Pin", "Unpin":
            rides(.slide, tabs)
        case "Split", "Even", "Maximize", "Close split", "Move within column", "Move across columns":
            found.append((.overshoot, overshoot(edges)))
            rides(.settle, edges)
        case "First summon", "Summon":
            rides(.settle, sheet)
        case "Dismiss":
            rides(.away, sheet)
        default:
            break
        }
        // How far under the strip the topmost canvas starts, and how the canvases cover the window from there down.
        let tops = samples.map { max(0, ($0.canvases.values.map(\.minY).min() ?? $0.bounds.minY) - $0.bounds.minY) }
        let covers = zip(samples, tops).map { sample, top in
            cover(Array(sample.canvases.values), in: sample.bounds.divided(atDistance: top, from: .minYEdge).remainder)
        }
        if ["Split", "Drag divider", "Drag corner", "Move within column", "Move across columns", "Even", "Maximize", "Close split",
            "Resize window"].contains(moment) {
            found.append((.underStrip, tops.max() ?? 0))
            found.append((.apart, covers.map(\.apart).max() ?? 0))
        }
        // A maximized split lies over its neighbors, which keep drawing under it.
        if ["Split", "Drag divider", "Drag corner", "Move within column", "Move across columns", "Even", "Close split",
            "Resize window"].contains(moment) {
            found.append((.overlap, covers.map(\.overlap).max() ?? 0))
        }
        return found
    }

    /// The display frame the first change showed in, counted from the run's last input before it, or nil when
    /// nothing changed. A value that comes or goes is a change too.
    static func response(_ track: Track, inputs: [Double]) -> Double? {
        guard let start = track.first?.values,
              let changed = track.firstIndex(where: { frame in
                  frame.values.count != start.count || frame.values.contains { key, value in
                      start[key].map { abs(value - $0) > 0.01 } ?? true
                  }
              }),
              let input = inputs.last(where: { $0 < track[changed].time }) else { return nil }
        return Double(track[...changed].count { $0.time > input })
    }

    /// The farthest any value went from where it began.
    static func travel(_ track: Track) -> Double {
        var first: [String: Double] = [:], most = 0.0
        for (_, values) in track {
            for (key, value) in values { most = max(most, abs(value - first[key, default: value])); first[key] = first[key] ?? value }
        }
        return most
    }

    /// Where each value began and ended, among the frames that held it.
    private static func ends(_ track: Track) -> [String: (first: Double, last: Double)] {
        var ends: [String: (first: Double, last: Double)] = [:]
        for (_, values) in track {
            for (key, value) in values { ends[key] = (ends[key]?.first ?? value, value) }
        }
        return ends
    }

    /// How long a motion took, from the last frame with everything where it began to the first with everything
    /// within half a point of where it ended, or 0 when nothing moved. A frame that comes more than 50 ms after the
    /// one before is the machine stalling, and the time it adds isn't the motion's, so that play isn't timed.
    static func settling(_ track: Track) -> Double? {
        let ends = ends(track)
        guard let moved = track.firstIndex(where: { $0.values.contains { abs($0.value - ends[$0.key]!.first) > 0.5 } }),
              let late = track.lastIndex(where: { $0.values.contains { abs($0.value - ends[$0.key]!.last) > 0.5 } }),
              moved <= late + 1
        else { return 0 }
        let frames = track[max(moved - 1, 0)...min(late + 1, track.count - 1)]
        let stalled = zip(frames, frames.dropFirst()).contains { $1.time - $0.time > 0.05 }
        return stalled ? nil : frames.last!.time - frames.first!.time
    }

    /// The farthest any value went past where it ended, or back from where it began.
    static func overshoot(_ track: Track) -> Double {
        let ends = ends(track)
        var most = 0.0
        for (_, values) in track {
            for (key, value) in values {
                let (first, last) = ends[key]!
                most = max(most, first == last ? abs(value - last) : max(value - max(first, last), min(first, last) - value))
            }
        }
        return most
    }

    /// How many frames held a value more than half a point from both where it began and where it ended.
    static func between(_ track: Track) -> Double {
        let ends = ends(track)
        return Double(track.count { frame in
            frame.values.contains { abs($0.value - ends[$0.key]!.first) > 0.5 && abs($0.value - ends[$0.key]!.last) > 0.5 }
        })
    }

    /// The widest strip of the window no canvas covers, and the deepest that two cover, in points. Every edge cuts
    /// the window into cells that are each covered whole or not at all.
    static func cover(_ canvases: [CGRect], in bounds: CGRect) -> (apart: Double, overlap: Double) {
        let xs = Set(canvases.flatMap { [$0.minX, $0.maxX] } + [bounds.minX, bounds.maxX])
            .filter { $0 >= bounds.minX && $0 <= bounds.maxX }.sorted()
        let ys = Set(canvases.flatMap { [$0.minY, $0.maxY] } + [bounds.minY, bounds.maxY])
            .filter { $0 >= bounds.minY && $0 <= bounds.maxY }.sorted()
        var apart = 0.0, overlap = 0.0
        for (left, right) in zip(xs, xs.dropFirst()) {
            for (top, bottom) in zip(ys, ys.dropFirst()) {
                let middle = CGPoint(x: (left + right) / 2, y: (top + bottom) / 2)
                let count = canvases.count { $0.contains(middle) }
                let depth = min(right - left, bottom - top)
                if count == 0 { apart = max(apart, depth) } else if count > 1 { overlap = max(overlap, depth) }
            }
        }
        return (apart, overlap)
    }

    // MARK: The run

    private static var samples: [Sample] = []
    /// When the run sent each input of the moment that plays, a press, a key or a command.
    private static var inputs: [Double] = []
    private static var moment: (name: String, content: NSView, strip: StripMotion, splits: () -> SplitsMotion?)?
    /// Each moment's rules in the order they first played, with the worst each measured.
    private static var worst: [(moment: String, rule: Rule, value: Double)] = []
    /// How many plays a stall kept from timing their spring.
    private static var untimed = 0

    /// Starts noting frames as a moment begins, from the frame it begins in. `splits` finds the shown tab's splits.
    static func begin(_ moment: String, in window: NSWindow, strip: StripMotion, splits: @escaping () -> SplitsMotion?) {
        guard let content = window.contentView else { return }
        self.moment = (moment, content, strip, splits)
        sample()
    }

    /// Notes that the run sent an input, so the frame its change shows in can be counted.
    static func input() {
        guard moment != nil else { return }
        inputs.append(CACurrentMediaTime())
    }

    /// Notes where every tab, canvas and the sheet are in the display frame that began at `time`, while a moment
    /// plays.
    static func sample(at time: Double = CACurrentMediaTime()) {
        guard let (_, content, strip, splits) = moment else { return }
        var sample = Sample(time: time)
        sample.bounds = content.bounds.divided(atDistance: StripMotion.height, from: .minYEdge).remainder
        for slot in strip.slots {
            sample.tabs[slot.id] = Span(x: slot.x.value - strip.scroll.value, width: slot.fadeWidth ?? slot.width.value)
        }
        sample.selection = Span(x: strip.selectionX.value - strip.scroll.value, width: strip.selectionWidth.value)
        sample.capsule = strip.capsuleWidth
        var glass: [ObjectIdentifier: CGRect] = [:]
        note(content, in: content, into: &sample.canvases, glass: &glass)
        // The place a moved split leaves is the theme's background over the window's glass, drawn in its tab's view
        // rather than a view of its own, so it counts where the splits' motion keeps it.
        if let motion = splits() {
            for canvas in motion.canvases where canvas.split == nil {
                let shown = motion.uncovered(canvas).intersection(sample.bounds)
                if !shown.isEmpty { sample.canvases[canvas.id] = shown }
            }
        }
        // Glass under a terminal or page is that canvas's own, where the strip doesn't cover it.
        let canvases = sample.canvases.values.map { $0.insetBy(dx: -0.5, dy: -0.5) }
        for (view, shown) in glass {
            let shown = shown.intersection(sample.bounds)
            if !shown.isEmpty, !canvases.contains(where: { $0.contains(shown) }) { sample.canvases[view] = shown }
        }
        if let sheet = QuickTerminal.shared.window, sheet.isVisible { sample.sheet = (sheet.frame, sheet.alphaValue) }
        samples.append(sample)
    }

    /// Measures the moment that played, once the run has rested and everything has settled.
    static func end() {
        guard let moment = moment?.name else { return }
        for (rule, value) in measure(moment, samples, inputs: inputs, reducesMotion: Motion.reducesMotion) {
            guard let value else { untimed += 1; continue }
            if let index = worst.firstIndex(where: { $0.moment == moment && $0.rule == rule }) {
                worst[index].value = max(worst[index].value, value)
            } else {
                worst.append((moment, rule, value))
            }
        }
        samples.removeAll(keepingCapacity: true)
        inputs.removeAll(keepingCapacity: true)
        self.moment = nil
    }

    /// Prints what every rule measured at its worst, and the design's words beside each one that broke.
    static func finish() {
        var lines = ["", "Each motion against docs/app/design.md, at its worst:"]
        var broken = 0
        for (moment, rule, value) in worst {
            let holds = rule.allowed.contains(value)
            if !holds { broken += 1 }
            let measured = rule.unit == "frames" ? String(Int(value)) : String(format: rule.unit == "s" ? "%.2f" : "%.1f", value)
            let line = moment.padding(toLength: 16, withPad: " ", startingAt: 0) + " \(rule.name) \(measured) \(rule.unit)"
            lines.append(holds ? line : line.padding(toLength: 52, withPad: " ", startingAt: 0) + " breaks \"\(rule.words)\"")
        }
        lines.append(broken == 0 ? "Every motion keeps the design's rules." : "\(broken) of these break the design's rules.")
        if untimed > 0 { lines.append("\(untimed) plays had a frame come over 50 ms late, so their springs weren't timed.") }
        FileHandle.standardOutput.write(Data((lines.joined(separator: "\n") + "\n").utf8))
    }

    /// Notes the part of each terminal and page that shows, inside every view that clips it, and the glass inside a
    /// canvas's clip, which is an empty canvas where no terminal or page covers it. The window's own glass lies under
    /// everything and nothing clips it, so it isn't one. A hidden tab's canvases are in the window too, and clear. A
    /// terminal draws its grid below the strip, so the strip's row is left out of what the canvases must cover.
    private static func note(_ view: NSView, in content: NSView, clip: CGRect = .infinite,
                             into canvases: inout [AnyHashable: CGRect], glass: inout [ObjectIdentifier: CGRect]) {
        guard !view.isHidden, view.alphaValue >= 0.99 else { return }
        var frame = view.convert(view.bounds, to: content)
        if !content.isFlipped { frame.origin.y = content.bounds.height - frame.maxY }
        let clip = view.clipsToBounds || view.layer?.masksToBounds == true ? clip.intersection(frame) : clip
        let shown = frame.intersection(clip)
        if view is MTKView || view is WKWebView {
            if !shown.isEmpty { canvases[ObjectIdentifier(view)] = shown }
        } else if view is NSVisualEffectView, clip != .infinite {
            if !shown.isEmpty { glass[ObjectIdentifier(view)] = shown }
        } else {
            for subview in view.subviews { note(subview, in: content, clip: clip, into: &canvases, glass: &glass) }
        }
    }
}
