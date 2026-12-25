// OSC 133 lets a shell mark each command: where its prompt starts, where its output starts and how it ended. zsh,
// bash and fish integrations send A as a prompt starts, C as a command starts running and D with its exit status as
// it ends. Thrush keeps each mark on the row it lands on, so the mark moves with its row through history, a resize
// and a replay, and a person can jump from command to command or select one command's output. zsh's also sends B as
// its prompt ends, where the command line starts, so a click there can move the cursor. Only the newest matters, so
// the terminal keeps that one cell rather than a mark on its row. fish asks with its A to hear such a click instead,
// and moves its cursor itself.

/// A command the shell ran, as its OSC 133 marks show it.
public struct TerminalCommand: Equatable, Sendable {
    /// What the command printed, as a copy of it reads, without the blank rows after its last text.
    public var output: String
    /// The command's exit status, once it has ended with one. A command that ends without one, as one still running
    /// when the next prompt starts does, has none.
    public var status: Int32?
    /// Whether the command still runs, so its output is what it has printed so far.
    public var isRunning: Bool

    public init(output: String, status: Int32?, isRunning: Bool) {
        self.output = output
        self.status = status
        self.isRunning = isRunning
    }
}

extension Terminal {
    /// The part of a command that starts on a row, which the shell marks with OSC 133.
    package enum CommandMark: Equatable, Sendable {
        /// A command's prompt starts on the row, with the command's exit status once it has ended with one. A prompt
        /// `erased` while its command ran, as `clear` erases it, moved to the row its command's output starts on.
        case prompt(status: Int32?, erased: Bool = false)
        /// A command's output starts on the row.
        case output

        package var isPrompt: Bool { if case .prompt = self { true } else { false } }

        /// Whether the prompt's command failed: it ended with a status other than 0, except 130, which ⌃C stops a
        /// command with.
        package var failed: Bool {
            guard case .prompt(let status?, _) = self else { return false }
            return status != 0 && status != 130
        }
    }

    /// The prompt the shell last started with OSC 133 A, and what its options asked for.
    package struct Prompt: Sendable {
        /// Whether the shell draws the whole prompt again at a new width, as zsh does, which its A says with redraw=1.
        /// A resize then keeps the prompt's rows for it, as `resize(to:)` says.
        let redraws: Bool
        /// Whether the shell moves its own cursor to a click on its command line, as fish does, which its A asks for
        /// with click_events=1. While it waits at the prompt, a click on the prompt's rows or below reaches it as a left
        /// press in SGR.
        let takesClicks: Bool

        init(options: Fields) {
            redraws = options.contains { $0.elementsEqual("redraw=1".utf8) }
            takesClicks = options.contains { $0.elementsEqual("click_events=1".utf8) }
        }

        /// The options a replay's A carries, as the shell's did.
        var options: String { (redraws ? ";redraw=1" : "") + (takesClicks ? ";click_events=1" : "") }
    }

    /// A command starting or ending, which a write reports in its ``Events`` so the app hears each as it happens.
    package enum CommandEvent: Equatable, Sendable {
        /// C started a command.
        case start
        /// D ended the running command with its exit status, or with none when D carried no number. A prompt that
        /// starts while a command runs ends it with none too.
        case end(status: Int32?)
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

    /// The last `count` commands in the normal buffer's history and screen, oldest first, even while the alternate
    /// screen shows. A prompt starts a command once the command runs, prints output or ends with a status, so the
    /// prompt the shell waits at isn't one, nor is a prompt left with an empty line or ⌃C. A command's output runs to
    /// the next prompt, or for the newest, to the last text on the screen. History drops a command's prompt before
    /// its output, so a command it reaches is gone whole.
    package func commands(last count: Int) -> [TerminalCommand] {
        var commands: [TerminalCommand] = []
        readCommands(last: count) { commands.append($0) }
        return commands.reversed()
    }

    /// Reads the last `count` commands as ``commands(last:)`` does, newest first, without making an array of them.
    package func readCommands(last count: Int, _ read: (TerminalCommand) -> Void) {
        if isAlternate { return showingNormal.readCommands(last: count, read) }
        var listed = 0, next = command(from: rowCount - 1, older: true), end = rowCount
        let newest = next
        while listed < count, let prompt = next {
            let isRunning = prompt == newest && commandRunning && self.prompt != nil
            let status = if case .prompt(let status, _)? = row(atAbsoluteIndex: prompt).mark { status } else { Int32?.none }
            let start = outputStart(of: prompt, before: end)
            if isRunning || status != nil || start != nil {
                let output = start.flatMap { output(from: $0, before: end) }.map { text(in: $0) } ?? ""
                read(TerminalCommand(output: output, status: status, isRunning: isRunning))
                listed += 1
            }
            (next, end) = (command(from: prompt - 1, older: true), prompt)
        }
    }

    /// The row the output of the command whose prompt starts on row `prompt` starts on, before row `end`: the prompt's
    /// own row once it's erased, or else the first row C marked after it. Nil when the command's output has no start.
    func outputStart(of prompt: Int, before end: Int) -> Int? {
        if case .prompt(_, erased: true)? = row(atAbsoluteIndex: prompt).mark { return prompt }
        return (prompt + 1..<end).first { row(atAbsoluteIndex: $0).mark == .output }
    }

    /// The rows of the command whose prompt starts on row `prompt`, through the row before the next prompt or the
    /// cursor's row for the newest command, or nil when no prompt starts there, as after a clear.
    package func commandRows(from prompt: Int) -> ClosedRange<Int>? {
        guard (0..<rowCount).contains(prompt), row(atAbsoluteIndex: prompt).mark?.isPrompt == true else { return nil }
        let last = command(from: prompt + 1, older: false).map { $0 - 1 } ?? history.count + cursorRow
        return prompt...max(prompt, last)
    }
}
