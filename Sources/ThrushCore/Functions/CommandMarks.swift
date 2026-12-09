// OSC 133 lets a shell mark each command: where its prompt starts, where its output starts and how it ended. zsh,
// bash and fish integrations send A as a prompt starts, C as a command starts running and D with its exit status as
// it ends. Thrush keeps each mark on the row it lands on, so the mark moves with its row through history, a resize
// and a replay, and a reader can jump from command to command or select one command's output. zsh's also sends B as
// its prompt ends, where the command line starts, so a click there can move the cursor. Only the newest matters, so
// the terminal keeps that one cell rather than a mark on its row. fish asks with its A to hear such a click instead,
// and moves its cursor itself.

extension Terminal {
    /// The part of a command that starts on a row, which the shell marks with OSC 133.
    package enum CommandMark: Equatable, Sendable {
        /// A command's prompt starts on the row. `failed` says whether the command failed, once it has ended.
        case prompt(failed: Bool?)
        /// A command's output starts on the row.
        case output

        package var isPrompt: Bool { if case .prompt = self { true } else { false } }
    }

    /// A command starting or ending, which a write reports in ``commandEvents`` so the app hears each as it happens.
    package enum CommandEvent: Equatable, Sendable {
        /// C started a command.
        case start
        /// D ended the running command with its exit status, or with none when D carried no number. A prompt that
        /// starts while a command runs ends it with none too.
        case end(status: Int32?)
    }

    /// The exit status D gives in decimal, saturating at the largest, or nil when it gives none or one that isn't a
    /// number. It stays the largest once the next digit would pass it, so it never overflows, on Wasm's 32-bit `Int`
    /// or anywhere else.
    static func exitStatus(_ digits: ArraySlice<UInt8>) -> Int32? {
        guard !digits.isEmpty else { return nil }
        var status: Int32 = 0
        for byte in digits {
            guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) else { return nil }
            let digit = Int32(byte - UInt8(ascii: "0"))
            status = status > (.max - digit) / 10 ? .max : status * 10 + digit
        }
        return status
    }

    /// The row the nearest command's prompt starts on, looking from `row` through older rows if `older`, or newer ones
    /// if not. Out of line, so its callers share one copy.
    @inline(never)
    package func command(from row: Int, older: Bool) -> Int? {
        var row = row
        while (0..<rowCount).contains(row) {
            if self.row(atAbsoluteIndex: row).mark?.isPrompt == true { return row }
            row += older ? -1 : 1
        }
        return nil
    }

    /// The rows of the command whose prompt starts on row `prompt`, through the row before the next prompt or the
    /// cursor's row for the newest command, or nil when no prompt starts there, as after a clear.
    package func commandRows(from prompt: Int) -> ClosedRange<Int>? {
        guard (0..<rowCount).contains(prompt), row(atAbsoluteIndex: prompt).mark?.isPrompt == true else { return nil }
        let last = command(from: prompt + 1, older: false).map { $0 - 1 } ?? history.count + cursorRow
        return prompt...max(prompt, last)
    }
}
