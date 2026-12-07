/// What a reader does with the commands a shell marks: jumping from one to the next, selecting one's output, and the
/// command bar in the grid's leading padding, which shows faintly under the pointer and in the accent where a jump
/// lands. Points are in the canvas's device pixels from its top-left corner, and commands are their prompts' absolute
/// rows. A full-screen program has no prompts, so none of it applies on the alternate screen.
extension Viewport {
    /// The finished command beside a point in the grid's leading padding, where its bar shows under the pointer and a
    /// click selects its output. The bar runs the command's height, so a point beside any of its rows finds it. A
    /// running command has no bar to click, and a padding too narrow for the bar finds nothing.
    package func command(at point: (x: Double, y: Double)) -> Int? {
        guard let terminal = box?.terminal, !terminal.isAlternate, let metrics, metrics.commandBar != nil,
              point.x >= 0, point.x < Double(metrics.x(0)),
              metrics.clip(height: height).contains(Int(point.y.rounded(.down))), let cell = cell(at: point),
              let prompt = terminal.command(from: cell.row, older: true),
              terminal.command(from: prompt + 1, older: false) != nil else { return nil }
        return prompt
    }

    /// The pointer rests at `point` with no button down, or leaves the canvas at nil. Beside a finished command, the
    /// command's bar fades in, and it fades out once the pointer leaves it. A program that tracks the pointer hears it
    /// instead. Returns whether the pointer is beside a command, where it shows as the arrow.
    @discardableResult
    package mutating func hoverCommand(at point: (x: Double, y: Double)?) -> Bool {
        let prompt = press == nil && !reportsPointer ? point.flatMap { command(at: $0) } : nil
        if let prompt {
            guard hoveredCommand?.prompt != prompt || hoveredCommand?.left == true else { return true }
            hoveredCommand = (prompt, false)
            rows.fadeHover(in: true)
        } else if hoveredCommand?.left == false {
            hoveredCommand?.left = true
            rows.fadeHover(in: false)
        }
        return prompt != nil
    }

    /// Where ⌘↑ goes, or ⌘↓ unless `older`: the position that puts the prompt of the nearest command above the view's
    /// top, or below it, at the top below the canvas's top `barHeight` pixels, as far as the content goes. The view's
    /// top is where a scroll in progress is headed, `from`, or else the position. The command it lands on shows its
    /// bar from the next frame. Past the last command, a terminal whose shell marks its commands goes to the latest.
    /// It's nil when there's nowhere to go. The view scrolls there as Latest does.
    package mutating func landOnCommand(older: Bool, from: Int? = nil, barHeight: Int = 0) -> Int? {
        guard let terminal = box?.terminal, !terminal.isAlternate, let band = shownBand(barHeight: barHeight)
        else { return nil }
        let start = from ?? position, covered = band.top - position, top = start + covered
        let row = older ? (top + rowHeight - 1) / rowHeight - 1 : top / rowHeight + 1
        guard let command = terminal.command(from: row, older: older) else {
            guard !older, abs(start - latest) > rowHeight / 2, terminal.command(from: row - 1, older: true) != nil
            else { return nil }
            landedCommand = nil
            return latest
        }
        let target = resting(at: command * rowHeight - covered)
        guard target != start else { return nil }
        landedCommand = command
        rows.land()
        return target
    }

    /// Selects the output of the finished command under a point, as ``Terminal/output(around:)`` finds it. Returns
    /// whether there was output to select.
    @discardableResult
    package mutating func selectOutput(at point: (x: Double, y: Double)) -> Bool {
        guard let box, let cell = cell(at: point), let output = box.terminal.output(around: cell.row) else { return false }
        selection = output
        return true
    }

    /// Selects the output of the command at the view's top, below the canvas's top `barHeight` pixels, or of the last
    /// finished command when the view is at the latest, as Select Output does. Returns whether there was output to
    /// select.
    @discardableResult
    package mutating func selectOutput(barHeight: Int = 0) -> Bool {
        guard let terminal = box?.terminal, !terminal.isAlternate, let band = shownBand(barHeight: barHeight)
        else { return false }
        // At the latest, the newest prompt waits for its command, so the command before it is the last that finished.
        let row = isAtLatest ? terminal.command(from: terminal.rowCount - 1, older: true).map { $0 - 1 }
            : band.top / rowHeight
        guard let row, let output = terminal.output(around: row) else { return false }
        selection = output
        return true
    }

    /// History drops its oldest rows, so the hovered and landed commands move up with their prompts, and one whose
    /// prompt is gone shows no bar.
    mutating func shiftCommands(by rows: Int) {
        if let hover = hoveredCommand { hoveredCommand = hover.prompt + rows >= 0 ? (hover.prompt + rows, hover.left) : nil }
        if let landed = landedCommand { landedCommand = landed + rows >= 0 ? landed + rows : nil }
    }
}
