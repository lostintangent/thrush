import Foundation
import ThrushCore

// A client that falls behind or reconnects gets one replay in place of the output it missed, so a replay
// has to rebuild everything the live terminal holds: what a checkpoint shows, and the state that only
// shows through later output. The check resumes a terminal from ThrushCore's replay after every write
// and resize of a case, and holds it to the live terminal from then on.

extension ConformanceCase {
    /// ThrushCore's replays of a case, with the live terminal's checkpoints, so a terminal resumed in another
    /// emulator can be held to what ThrushCore showed.
    package struct Replays: Encodable {
        var replays: [Replay]
        /// What each write, resize and focus step showed, in step order.
        var shown: [Checkpoint]
        /// The full checkpoint at the end, then what each part of the probe shows.
        var end: [Checkpoint]
    }

    /// ThrushCore's replay after one step, and where a terminal resumed from it first differs from the live one.
    package struct Replay: Encodable {
        /// The index in `steps` of the write or resize the replay follows.
        var step: Int
        var bytes: Data
        /// The live terminal's full checkpoint after the step, named `replay`.
        var live: Checkpoint
        var divergence: Divergence?
    }

    /// The first point where a resumed terminal differs from the live one, with every difference there.
    struct Divergence: Encodable {
        /// `replay` for right after the replay, `step n` for after a later step, or `end`.
        var at: String
        var differences: [String]
    }

    /// Resumes a terminal from ThrushCore's replay after every write and resize, and compares it with the
    /// live terminal right away, after each later step and at the end.
    ///
    /// Right away and at the end, the comparison includes history and the normal screen behind the
    /// alternate one, and what `probe` shows on a copy of each terminal. The probe asks and prints whatever
    /// reveals the state a checkpoint can't show, such as the saved cursor or tab stops, in parts that
    /// each end with a visible checkpoint.
    package func replays(probe: [[UInt8]]) -> Replays {
        // The live terminal after each step that acts on it, with what that step showed.
        var terminal = Terminal(size: Terminal.Size(columns: size[0], rows: size[1]), palette: thrushPalette)
        var live: [(step: Int, terminal: Terminal, shown: Checkpoint)] = []
        for (index, step) in steps.enumerated() {
            if case .checkpoint = step { continue }
            let sent = terminal.perform(step)
            live.append((index, terminal, Checkpoint(terminal, name: "step \(index)", includesHistory: false, sent: sent)))
        }
        let end = Self.state(of: terminal, at: "end", probe: probe)

        let replays = live.indices.compactMap { position -> Replay? in
            let point = live[position]
            switch steps[point.step] {
            case .write, .resize: break
            default: return nil
            }
            let bytes = point.terminal.replay()
            var resumed = point.terminal
            resumed.prepareForReplay(at: resumed.size)
            let replies = resumed.write(bytes)
            // Turning focus reporting on reports focus, so the program hears the resumed client's focus.
            let report = point.terminal.encode(.focus(point.terminal.isFocused))
            let state = Self.state(of: point.terminal, at: "replay", probe: probe)
            func divergence() -> Divergence? {
                var differences = replies == report ? [] :
                    ["replies: live \(Checkpoint.printable(report)), resumed \(Checkpoint.printable(replies))"]
                // A client hears a bell or a notification only as the program sends it, never again from a replay.
                if resumed.events.bells > 0 { differences.append("bells: live none, resumed \(resumed.events.bells)") }
                if !resumed.events.notifications.isEmpty {
                    differences.append("notifications: live none, resumed \(resumed.events.notifications.count)")
                }
                differences += Self.differences(Self.state(of: resumed, at: "replay", probe: probe), from: state)
                if !differences.isEmpty { return Divergence(at: "replay", differences: differences) }
                for later in live[(position + 1)...] {
                    let sent = resumed.perform(steps[later.step])
                    let shown = Checkpoint(resumed, name: later.shown.name, includesHistory: false, sent: sent)
                    let differences = shown == later.shown ? [] : Self.differences([shown], from: [later.shown])
                    if !differences.isEmpty { return Divergence(at: later.shown.name, differences: differences) }
                }
                let atEnd = Self.differences(Self.state(of: resumed, at: "end", probe: probe), from: end)
                return atEnd.isEmpty ? nil : Divergence(at: "end", differences: atEnd)
            }
            return Replay(step: point.step, bytes: Data(bytes), live: state[0], divergence: divergence())
        }
        return Replays(replays: replays, shown: live.map(\.shown), end: end)
    }

    /// A terminal's full checkpoint, then the checkpoint each part of `probe` leaves on a copy.
    private static func state(of terminal: Terminal, at name: String, probe: [[UInt8]]) -> [Checkpoint] {
        var probed = terminal
        return [Checkpoint(terminal, name: name, includesHistory: true, sent: Checkpoint.Sent())] + probe.indices.map { part in
            let sent = probed.perform(.write(probe[part]))
            return Checkpoint(probed, name: "probe \(part + 1)", includesHistory: false, sent: sent)
        }
    }

    /// Each difference as `path: live …, resumed …`, after the name of the probe part that shows it.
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
                let part = difference.checkpoint.hasPrefix("probe") ? "\(difference.checkpoint) " : ""
                let (live, resumed) = excerpts(difference.reference, difference.thrush)
                return "\(part)\(difference.path): live \(live), resumed \(resumed)"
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
