import Foundation
import ThrushCore

// A client that falls behind or reconnects gets one replay in place of the output it missed, so a replay
// has to rebuild everything the live terminal holds: what a checkpoint shows, and the state that only
// shows through later output.

extension ConformanceCase {
    /// ThrushCore's replay after one step, and how a terminal resumed from it compares with the live one.
    package struct Replay: Encodable {
        /// The case's name, and the colors and widths the reference needs to resume it.
        var name: String
        var palette: Colors?
        var unicode: String?
        /// The index in `steps` of the write or resize the replay follows.
        var step: Int
        /// The replay, then the probe if it was asked for, and what the live terminal shows after each, which any
        /// client resumed from the replay shows too.
        var writes: [Data]
        var live: [Checkpoint]
        /// What differs at the first point where a resumed ThrushCore differs from the live one, if any does.
        var differences: [String]
    }

    /// Resumes a terminal from ThrushCore's replay after every write and resize, and compares it with the
    /// live terminal right away, after each later step and at the end.
    ///
    /// Right away and at the end, the comparison includes history, the normal screen behind the alternate
    /// one and what the probe shows on a copy of each terminal.
    package func replays(withProbe: Bool) -> [Replay] {
        // The live terminal after each step that acts on it, with what that step showed.
        var terminal = Terminal(size: Terminal.Size(columns: size[0], rows: size[1]), palette: thrushPalette)
        var live: [(step: Int, terminal: Terminal, shown: Checkpoint)] = []
        for (index, step) in steps.enumerated() {
            if case .checkpoint = step { continue }
            let sent = terminal.perform(step)
            live.append((index, terminal, Checkpoint(terminal, name: "step \(index)", includesHistory: false, sent: sent)))
        }
        let end = Self.state(of: terminal, at: "end")

        return live.indices.compactMap { position in
            let point = live[position]
            if case .focus = steps[point.step] { return nil }
            let bytes = point.terminal.replay(), state = Self.state(of: point.terminal, at: "replay")
            func differences() -> [String] {
                var resumed = point.terminal
                resumed.prepareForReplay(at: resumed.size)
                let replies = resumed.write(bytes)
                // Turning focus reporting on reports focus, so the program hears the resumed client's focus.
                let report = point.terminal.encode(.focus(point.terminal.isFocused))
                var differences = replies == report ? [] :
                    ["replies: live \(Checkpoint.printable(report)), resumed \(Checkpoint.printable(replies))"]
                // A client hears a bell or a notification only as the program sends it, never again from a replay.
                if resumed.events.bells > 0 { differences.append("bells: live none, resumed \(resumed.events.bells)") }
                if !resumed.events.notifications.isEmpty {
                    differences.append("notifications: live none, resumed \(resumed.events.notifications.count)")
                }
                differences += Self.differences(Self.state(of: resumed, at: "replay"), from: state)
                for later in live[(position + 1)...] where differences.isEmpty {
                    let sent = resumed.perform(steps[later.step])
                    let shown = Checkpoint(resumed, name: later.shown.name, includesHistory: false, sent: sent)
                    if shown != later.shown { differences = Self.differences([shown], from: [later.shown]) }
                }
                return differences.isEmpty ? Self.differences(Self.state(of: resumed, at: "end"), from: end) : differences
            }
            let writes = [bytes] + (withProbe ? Self.probe : [])
            return Replay(name: name, palette: palette, unicode: unicode, step: point.step, writes: writes.map { Data($0) },
                          live: Array(state.prefix(writes.count)), differences: differences())
        }
    }

    /// A terminal's full checkpoint, then what each part of the probe shows on a copy, then what ThrushCore answers
    /// on another.
    private static func state(of terminal: Terminal, at name: String) -> [Checkpoint] {
        var checkpoints = [Checkpoint(terminal, name: name, includesHistory: true, sent: Checkpoint.Sent())]
        var probed = terminal
        for (index, part) in probe.enumerated() {
            let sent = probed.perform(.write(part))
            checkpoints.append(Checkpoint(probed, name: "\(name) probe \(index + 1)", includesHistory: false, sent: sent))
        }
        var asked = terminal
        let answers = asked.perform(.write(questions))
        return checkpoints + [Checkpoint(asked, name: "\(name) answers", includesHistory: false, sent: answers)]
    }

    /// Shows the state a checkpoint can't, in parts that each end with a visible checkpoint, so nothing a part
    /// prints hides another's. Any client shows these alike.
    private static let probe: [[UInt8]] = {
        let esc = "\u{1b}", csi = "\u{1b}[", osc = "\u{1b}]", st = "\u{1b}\\"
        let colors = [10, 11, 12].map { "\(osc)\($0);?\(st)" }.joined()
            + (0..<256).map { "\(osc)4;\($0);?\(st)" }.joined()
        let screen = [
            // The pen, the character set and a pending wrap, as the next character shows them.
            "x",
            // The saved cursor's place, pen and character set.
            "\(esc)8x",
            // The character set in each slot, where DEC graphics draw q as a line, then tab stops, as where each
            // tab lands.
            "\(csi)?6l\u{0f}q\u{0e}q\(esc)nq\(esc)oq\u{0f}\r" + String(repeating: "\t\(csi)6n", count: 32),
            // The scroll margins. CPR counts from the top margin in origin mode, so each margin row is saved, then
            // restored with origin mode off and reported.
            "\(csi)?6h\(esc)7\(csi)?6l\(esc)8\(csi)6n\(csi)?6h\(csi)999B\(esc)7\(csi)?6l\(esc)8\(csi)6n",
        ]
        // The screen the program is on, then the normal screen, which leaving the alternate one restores, and the
        // alternate one, then the colors programs set.
        let parts = screen + ["\(csi)?1049l" + screen[0]] + screen[1...] + ["\(csi)?1049h" + screen[0]] + screen[1...] + [colors]
        return parts.map { Array($0.utf8) }
    }()

    /// Shows what only ThrushCore keeps or answers in its own way: the text the cursor follows, which a combining
    /// mark joins and REP repeats, every mode, and each screen's saved modes and keyboard flags.
    private static let questions: [UInt8] = {
        let esc = "\u{1b}", csi = "\u{1b}["
        let modes = [1, 3, 5, 6, 7, 8, 9, 12, 25, 45, 47, 66, 67, 69, 1000, 1001, 1002, 1003, 1004, 1005, 1006, 1007, 1015,
                     1016, 1047, 1048, 1049, 2004, 2026, 2027, 2031]
        let screen = "\(esc)8\(csi)6n\(csi)?6$p\(csi)?7$p" + String(repeating: "\(csi)?u\(csi)<u", count: 8)
        return Array(("\u{0301}\(csi)b\(csi)4$p\(csi)20$p" + modes.map { "\(csi)?\($0)$p" }.joined()
            + "\(screen)\(csi)?1049l\(screen)\(csi)?1049h\(screen)").utf8)
    }()

    /// Each difference as `path: live …, resumed …`, after the name of the checkpoint that shows it.
    ///
    /// A replay gives a link without an id an id of its own, so its pieces stay one link, and a resumed link
    /// can carry that id only where the live one has none.
    package static func differences(_ resumed: [Checkpoint], from live: [Checkpoint]) -> [String] {
        zip(live, resumed).flatMap { live, resumed in
            var resumed = resumed
            resumed.links = resumed.links?.enumerated().map { index, link in
                guard let anonymous = live.links?.dropFirst(index).first, anonymous.hasPrefix(";"),
                      link.hasSuffix(anonymous) else { return link }
                let id = link.dropLast(anonymous.count), number = id.dropFirst(Terminal.replayLinkIDPrefix.count)
                return id.hasPrefix(Terminal.replayLinkIDPrefix) && !number.isEmpty
                    && number.utf8.allSatisfy((UInt8(ascii: "0")...UInt8(ascii: "9")).contains) ? anonymous : link
            }
            return resumed.differences(from: live).map { difference in
                let (live, resumed) = excerpts(difference.reference, difference.thrush)
                return "\(difference.checkpoint) \(difference.path): live \(live), resumed \(resumed)"
            }
        }
    }

    /// Long values, such as a probe's replies, from shortly before where they first differ.
    private static func excerpts(_ first: String, _ second: String, length: Int = 80) -> (String, String) {
        guard first.count > length || second.count > length else { return (first, second) }
        let common = zip(first, second).prefix { $0 == $1 }.count
        let start = max(0, common - length / 4)
        func excerpt(_ text: String) -> String {
            let tail = text.dropFirst(start)
            return (start > 0 ? "…" : "") + tail.prefix(length) + (tail.count > length ? "…" : "")
        }
        return (excerpt(first), excerpt(second))
    }
}
