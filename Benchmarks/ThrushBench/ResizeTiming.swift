import ThrushCore

/// One resize of every pass through a recording or a session, and the history it reflowed.
struct ResizeTiming: Encodable {
    let from: BenchmarkGrid
    let to: BenchmarkGrid
    let alternate: Bool
    let historyRowsBefore: Int
    let normalHistoryRowsBefore: Int
    let timing: Timing

    /// The resizes each pass of `name` made in the same order. Each must fit a frame, so a drag that resizes keeps up.
    static func timings(_ passes: [[Resize]], in name: String) throws -> [ResizeTiming] {
        try passes[0].enumerated().map { index, resize in
            let timing = Timing(passes.map { $0[index].pass })
            try timing.checkFitsAFrame("\(name)'s resize \(resize.from) → \(resize.to)")
            return ResizeTiming(from: resize.from, to: resize.to, alternate: resize.alternate,
                                historyRowsBefore: resize.history, normalHistoryRowsBefore: resize.normalHistory,
                                timing: timing)
        }
    }

    /// A person resizes the window while zsh waits at its two-line prompt, marked redraw=1, below 1,000 rows of
    /// build output in history, through the grids the recordings resize to. After each resize zsh moves up by the
    /// rows its prompt took at the old width and draws the prompt whole, untimed, and it must land on those rows.
    static func atPrompt() throws -> [ResizeTiming] {
        let output = (1...1_100).map {
            "compiling Sources/ThrushCore/File\($0).swift" + String(repeating: " ok", count: $0 % 40)
        }
        let path = "~/Desktop/thrush/Sources/ThrushCore on main via swift 6.2", command = "% swift build"
        let prompt = path + "\r\n" + command
        let session = Array((output.joined(separator: "\r\n") + "\r\n\u{1b}]133;A;redraw=1\u{7}" + prompt).utf8)
        let passes = try (0..<28).map { _ in
            var terminal = Terminal(size: BenchmarkGrid.desktop.size)
            guard terminal.write(session).isEmpty, terminal.history.count == 1_000 else {
                throw BenchmarkError("The build at a zsh prompt must fill 1000 history rows without a reply.")
            }
            return try [BenchmarkGrid.portrait, .landscape, .desktop].map { grid in
                let resize = Resize(&terminal, to: grid)
                let above = (path.count + resize.from.columns - 1) / resize.from.columns
                _ = terminal.write(Array("\r\u{1b}[\(above)A\u{1b}[J\(prompt)".utf8))
                let rows = terminal.rows.map(\.text), last = terminal.cursorRow
                let drawn = stride(from: 0, to: path.count, by: grid.columns).map {
                    String(path.dropFirst($0).prefix(grid.columns))
                } + [command]
                guard last >= drawn.count, Array(rows[(last + 1 - drawn.count)...last]) == drawn,
                      rows[last - drawn.count].hasSuffix(" ok"), rows.filter({ $0 == command }).count == 1 else {
                    throw BenchmarkError("zsh's prompt at \(grid) must draw again once, below the build's output.")
                }
                return resize
            }
        }.dropFirst(3)
        return try timings(Array(passes), in: "zsh prompt")
    }
}

/// One timed resize, and what the terminal held before it.
struct Resize {
    let from: BenchmarkGrid
    let to: BenchmarkGrid
    let alternate: Bool
    let history: Int
    let normalHistory: Int
    private(set) var pass = Pass()

    init(_ terminal: inout Terminal, to grid: BenchmarkGrid) {
        (from, to) = (BenchmarkGrid(terminal.size), grid)
        alternate = terminal.isAlternate
        (history, normalHistory) = (terminal.history.count, terminal.normalHistory.count)
        pass.time { terminal.resize(to: grid.size) }
    }
}
