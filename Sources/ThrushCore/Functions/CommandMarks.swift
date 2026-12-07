// OSC 133 lets a shell mark each command: where its prompt starts, where its output starts and how it ended. zsh,
// bash and fish integrations send A as a prompt starts, C as a command starts running and D with its exit status as
// it ends. Thrush keeps each mark on the row it lands on, so the mark moves with its row through history, a resize
// and a replay, and a reader can jump from command to command or select one command's output.

extension Terminal {
    /// The part of a command that starts on a row, which the shell marks with OSC 133.
    package enum CommandMark: Equatable, Sendable {
        /// A command's prompt starts on the row. `failed` says whether the command failed, once it has ended.
        case prompt(failed: Bool?)
        /// A command's output starts on the row.
        case output

        package var isPrompt: Bool { if case .prompt = self { true } else { false } }
    }

    /// The row the nearest command's prompt starts on, looking from `row` through older rows if `older`, or newer ones
    /// if not.
    package func command(from row: Int, older: Bool) -> Int? {
        var row = row
        while (0..<rowCount).contains(row) {
            if self.row(atAbsoluteIndex: row).mark?.isPrompt == true { return row }
            row += older ? -1 : 1
        }
        return nil
    }
}
