/// What a reader does with the commands a shell marks: jumping from one to the next, finding one's output, and the
/// command bar in the grid's leading padding, which shows faintly under the pointer and in the accent where a jump
/// lands. Points are in the canvas's device pixels from its top-left corner, and commands are their prompts' absolute
/// rows. A full-screen program has no prompts, so none of it applies on the alternate screen.
extension Viewport {
    /// The rows of the finished command beside a point in the grid's leading padding, from its prompt's, where its bar
    /// shows under the pointer and a click selects its output. The bar runs the command's height, so a point beside
    /// any of its rows finds it. A running command has no bar to click, and a padding too narrow for the bar finds
    /// nothing.
    package func command(at point: (x: Double, y: Double)) -> ClosedRange<Int>? {
        guard let box, !box.terminal.isAlternate, let metrics, metrics.commandBar != nil,
              point.x >= 0, point.x < Double(metrics.x(0)),
              metrics.clip(height: height).contains(Int(point.y.rounded(.down))), let cell = cell(at: point)
        else { return nil }
        if let hovered = hoveredCommand?.rows, hovered.contains(cell.row) { return hovered }
        guard let prompt = box.terminal.command(from: cell.row, older: true),
              let next = box.terminal.command(from: prompt + 1, older: false) else { return nil }
        return prompt...next - 1
    }

    /// The pointer rests at `point` with no button down, or leaves the canvas at nil. Beside a finished command, the
    /// command's bar fades in, and it fades out once the pointer leaves it. A program that tracks the pointer hears it
    /// instead. Returns whether the pointer is beside a command, where it shows as the arrow.
    @discardableResult
    package mutating func hoverCommand(at point: (x: Double, y: Double)?) -> Bool {
        let command = press == nil && !reportsPointer ? point.flatMap { self.command(at: $0) } : nil
        if let command {
            guard hoveredCommand?.rows != command || hoveredCommand?.left == true else { return true }
            hoveredCommand = (command, false)
            rows.fadeHover(in: true)
        } else if hoveredCommand?.left == false {
            hoveredCommand?.left = true
            rows.fadeHover(in: false)
        }
        return command != nil
    }

    /// Where ⌘↑ goes, or ⌘↓ unless `older`: the position that puts the prompt of the nearest command above the view's
    /// top, or below it, at the top below the canvas's top `barHeight` pixels, as far as the content goes. The view's
    /// top is where a scroll in progress is headed, `from`, or else the position, and a prompt within half a row of it
    /// counts as at the top, since a browser can rest a scroll a pixel from where it was sent. The command it lands on
    /// shows its bar from the next frame. Past the last command, a terminal whose shell marks its commands goes to the
    /// latest. It's nil when there's nowhere to go. The view scrolls there as Latest does.
    package mutating func landOnCommand(older: Bool, from: Int? = nil, barHeight: Int = 0) -> Int? {
        guard let box, !box.terminal.isAlternate, let band = shownBand(barHeight: barHeight) else { return nil }
        let start = from ?? position, covered = band.top - position, height = rowHeight
        let row = (start + covered + height / 2) / height + (older ? -1 : 1)
        guard let command = box.terminal.command(from: row, older: older) else {
            let latest = latest
            guard !older, abs(start - latest) > height / 2, box.terminal.command(from: row - 1, older: true) != nil
            else { return nil }
            landedCommand = nil
            return latest
        }
        let target = resting(at: command * height - covered)
        guard target != start else { return nil }
        landedCommand = command
        rows.land()
        return target
    }

    /// The output of the finished command around a point, as ``Terminal/output(around:)`` finds it, which Select
    /// Output and Copy Output take from a menu shown there. It's nil where the command printed nothing.
    package func output(at point: (x: Double, y: Double)) -> Selection? {
        guard let box, let cell = cell(at: point) else { return nil }
        return box.terminal.output(around: cell.row)
    }

    /// The output Select Output takes: the command's at the view's top, below the canvas's top `barHeight` pixels, or
    /// the last finished command's when the view is at the latest. It's nil where that command printed nothing.
    package func output(barHeight: Int = 0) -> Selection? {
        guard let box, !box.terminal.isAlternate, let band = shownBand(barHeight: barHeight) else { return nil }
        // At the latest, the newest prompt waits for its command, so the command before it is the last that finished.
        let row = isAtLatest ? box.terminal.command(from: box.terminal.rowCount - 1, older: true).map { $0 - 1 }
            : band.top / rowHeight
        return row.flatMap { box.terminal.output(around: $0) }
    }

    // MARK: The command line

    /// The report a click at `point` sends a shell that asked with its prompt's A to hear clicks on its command line,
    /// as fish does, which moves its cursor there itself: a left press, on the prompt's rows or below. It's nil
    /// elsewhere, while the program tracks the pointer or doesn't hear input, and for a shell that didn't ask, whose
    /// cursor ``arrows(to:)`` walks instead.
    package func clickReport(at point: (x: Double, y: Double)) -> Terminal.Input.Pointer? {
        guard programListens, let box, box.terminal.modes.mouseTracking == .off, let cell = cell(at: point) else {
            return nil
        }
        let press = Terminal.Input.Pointer(.press, button: .left, row: cell.row - historyCount, column: cell.column)
        // Without tracking, the terminal encodes a left press only for a shell that takes clicks where it lands.
        return box.terminal.encode(.pointer(press)).isEmpty ? nil : press
    }

    /// The arrow, and how many times to press it, that walk the shell's cursor to the character under `point` on the
    /// command line it waits at, as the shell marks it with B. It's nil off the command line, at the cursor, while the
    /// program tracks the pointer or doesn't hear input, and when the cursor isn't on the command line's logical line.
    /// A wide character takes one press, and a point on either half finds it. A point past the text finds its end, and
    /// the text ends at the first cell nothing was printed in, so the space before a right prompt isn't part of it.
    package func arrows(to point: (x: Double, y: Double)) -> (key: Terminal.Input.Key, count: Int)? {
        guard programListens, let box, box.terminal.modes.mouseTracking == .off,
              let start = box.terminal.commandLineStart, let cell = cell(at: point) else { return nil }
        let terminal = box.terminal, columns = terminal.size.columns
        let last = terminal.logicalRows(containing: start.row).upperBound
        let cursor = Cell(row: terminal.history.count + terminal.cursorRow, column: terminal.cursorColumn)
        guard cursor >= start, cell >= start, cursor.row <= last, cell.row <= last else { return nil }
        // A cell's character is the number of characters that end at or before it. One that ends a row that wraps on
        // ends before the next row's first cell.
        let far = max(cursor, cell)
        var count = 0, row = start.row, column = start.column
        walk: while row <= last {
            let cells = terminal.row(atAbsoluteIndex: row), end = row < last ? terminal.textEnd(in: row) : columns
            while column < end {
                let character = cells[column]
                column += max(1, character.width)
                let after = Cell(row: row, column: column)
                guard !character.text.isEmpty, after <= far else { break walk }
                count += (after <= cell ? 1 : 0) - (after <= cursor ? 1 : 0)
            }
            (row, column) = (row + 1, 0)
        }
        return count == 0 ? nil : (count > 0 ? .right : .left, abs(count))
    }

    /// History drops its oldest rows, so the hovered and landed commands move up with their prompts, and one whose
    /// prompt is gone shows no bar.
    mutating func shiftCommands(by rows: Int) {
        if let hover = hoveredCommand {
            let shifted = hover.rows.lowerBound + rows...hover.rows.upperBound + rows
            hoveredCommand = shifted.lowerBound >= 0 ? (shifted, hover.left) : nil
        }
        if let landed = landedCommand { landedCommand = landed + rows >= 0 ? landed + rows : nil }
    }

    /// New content rewrites only the screen, since history keeps its rows apart from those it drops, so the hovered
    /// command's end is found again from where it meets the screen, and its prompt checked only on the screen. A
    /// command whose prompt is gone, as after a clear, shows no bar, and the alternate screen shows none.
    mutating func findHoveredCommand() {
        guard let hover = hoveredCommand, let box else { return }
        let prompt = hover.rows.lowerBound, screen = box.terminal.history.count
        let next = !box.terminal.isAlternate
            && (prompt < screen || box.terminal.command(from: prompt, older: false) == prompt)
            ? box.terminal.command(from: max(prompt + 1, min(hover.rows.upperBound + 1, screen)), older: false) : nil
        hoveredCommand = next.map { (prompt...$0 - 1, hover.left) }
    }
}
