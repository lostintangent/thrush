// Applies Select Graphic Rendition (SGR) parameters to the pen, the style the next text prints with.
// A single command can change several attributes, so its parameters take effect in order.

extension Terminal.Style {
    /// A parameter and its colon subparameters, of which a color with a color-space identifier needs up to five.
    /// An omitted subparameter remains distinct from a literal zero.
    private struct Parameter {
        let value: Int
        var subparameters: InlineArray<5, Int32>?

        init(_ value: Int) { self.value = value }

        subscript(_ index: Int) -> Int? {
            guard let subparameters, subparameters[index] >= 0 else { return nil }
            return Int(subparameters[index])
        }
    }

    /// Reads one parameter at a time, with its colon subparameters, and applies each as it's read. The final byte is already known, so an interrupted control can never
    /// change the style.
    @inline(never)
    mutating func applySGR(_ bytes: Span<UInt8>) {
        var index = 0
        var remainingParameters = Parameters.limit
        var remainingSubparameters = Parameters.limit
        applyRenditions {
            guard remainingParameters > 0 else { return nil }
            remainingParameters -= 1
            var parameter = Parameter(Parameters.number(in: bytes, at: &index) ?? 0)
            if index < bytes.count, bytes[index] == Parameters.colon {
                var subparameters = InlineArray<5, Int32>(repeating: -1)
                var count = 0
                repeat {
                    index += 1
                    let value = Parameters.number(in: bytes, at: &index)
                    if remainingSubparameters > 0 {
                        remainingSubparameters -= 1
                        if count < subparameters.count { subparameters[count] = Int32(value ?? -1) }
                        count += 1
                    }
                } while index < bytes.count && bytes[index] == Parameters.colon
                if count > 0 { parameter.subparameters = subparameters }
            }
            if index < bytes.count {
                index += 1 // The semicolon starts another parameter, even when it is the last byte.
            } else {
                remainingParameters = 0
            }
            return parameter
        }
    }

    /// Each parameter changes one attribute, and 38, 48 and 58 take their color from the parameters after them too.
    @inline(__always)
    private mutating func applyRenditions(next: () -> Parameter?) {
        while let parameter = next() {
            switch parameter.value {
            case 0: resetRenditions()
            case 1: bold = true
            case 2: dim = true
            case 3: italic = true
            // 4:1 through 4:5 choose the style and 4:0 removes it. Any other style is single.
            case 4: underline = Terminal.Underline(rawValue: UInt8(clamping: parameter[0] ?? 1)) ?? .single
            case 5: blink = true
            case 7: inverse = true
            case 8: invisible = true
            case 9: strikethrough = true
            case 21: underline = .double
            case 22:
                bold = false
                dim = false
            case 23: italic = false
            case 24: underline = .none
            case 25: blink = false
            case 27: inverse = false
            case 28: invisible = false
            case 29: strikethrough = false
            case 30...37: foreground = .indexed(UInt8(parameter.value - 30))
            case 40...47: background = .indexed(UInt8(parameter.value - 40))
            case 90...97: foreground = .indexed(UInt8(parameter.value - 90 + 8))
            case 100...107: background = .indexed(UInt8(parameter.value - 100 + 8))
            case 39: foreground = .default
            case 49: background = .default
            case 38, 48, 58:
                // 38:5:n and 38:2:cs:r:g:b hold the whole color in subparameters, where cs names a color space and can
                // be empty. 38;5;n and 38;2;r;g;b hold it in the parameters that follow. Another mode takes four
                // parameters, and mode 0 five, and sets no color.
                var mode = parameter[0] ?? 0
                var values = InlineArray<3, Int>(repeating: 0)
                if parameter.subparameters != nil {
                    for index in 0..<3 { values[index] = parameter[(mode == 2 ? 2 : 1) + index] ?? 0 }
                } else {
                    guard let selected = next()?.value else { return }
                    mode = selected
                    for index in 0..<(mode == 5 ? 1 : mode == 2 ? 3 : mode == 0 ? 5 : 4) {
                        guard let value = next()?.value else { break }
                        if index < 3 { values[index] = value }
                    }
                }
                let byte = { UInt8(truncatingIfNeeded: values[$0]) }
                guard mode == 5 || mode == 2 else { continue }
                let color: Terminal.Color = mode == 5 ? .indexed(byte(0)) : .rgb(byte(0), byte(1), byte(2))
                switch parameter.value {
                case 38: foreground = color
                case 48: background = color
                default: underlineColor = color
                }
            case 53: overline = true
            case 55: overline = false
            case 59: underlineColor = .default
            default: break
            }
        }
    }

    /// The SGR parameters that turn `previous` into this style. A style that only adds or replaces
    /// renditions writes what changed. One that turns any off starts over from 0, since a parameter
    /// like 22 turns off more than one, and so does a style without a previous one. The link is not a
    /// rendition, so OSC 8 sets it separately.
    func renditionParameters(from previous: Self?) -> String {
        let base = previous.flatMap { turnsOff($0) ? nil : $0 }
        var parameters = base == nil ? "0" : ""
        let from = base ?? Self()
        func add(_ code: String) { parameters += parameters.isEmpty ? code : ";" + code }
        if bold && !from.bold { add("1") }
        if dim && !from.dim { add("2") }
        if italic && !from.italic { add("3") }
        if underline != from.underline { add(underline == .single ? "4" : "4:" + String(underline.rawValue)) }
        if blink && !from.blink { add("5") }
        if inverse && !from.inverse { add("7") }
        if invisible && !from.invisible { add("8") }
        if strikethrough && !from.strikethrough { add("9") }
        if overline && !from.overline { add("53") }
        func add(_ color: Terminal.Color, replacing old: Terminal.Color, _ parameter: Int) {
            guard color != old else { return }
            switch color {
            case .default: break
            // The 16 colors have their own parameters, 30 to 37 and 90 to 97 for the text and 40 to 47
            // and 100 to 107 for the background. The underline color has none.
            case .indexed(let index) where index < 16 && parameter != 58:
                add(String(parameter - 8 + (index < 8 ? Int(index) : Int(index) + 52)))
            case .indexed(let index): add(String(parameter) + ";5;" + String(index))
            case .rgb(let r, let g, let b): add(String(parameter) + ";2;" + String(r) + ";" + String(g) + ";" + String(b))
            }
        }
        add(foreground, replacing: from.foreground, 38)
        add(background, replacing: from.background, 48)
        add(underlineColor, replacing: from.underlineColor, 58)
        return parameters
    }

    /// DECRPSS answers DECRQSS for SGR, which programs ask to learn which underline styles the terminal
    /// keeps, with the SGR that restores the pen. It answers 0 for every other setting.
    // Out of line, so building the answer stays out of `write`, where the DCS dispatch inlines.
    @inline(never)
    func statusString(_ payload: [UInt8]) -> String {
        payload.elementsEqual("m".utf8) ? "\u{1b}P1$r\(renditionParameters(from: nil))m\u{1b}\\" : "\u{1b}P0$r\u{1b}\\"
    }

    /// Whether this style turns off a rendition `previous` has. Returning a color or the underline to
    /// its default turns it off, while changing it to another replaces it.
    private func turnsOff(_ previous: Self) -> Bool {
        previous.bold && !bold || previous.dim && !dim || previous.italic && !italic
            || previous.blink && !blink || previous.inverse && !inverse || previous.invisible && !invisible
            || previous.strikethrough && !strikethrough || previous.overline && !overline
            || previous.underline != .none && underline == .none
            || previous.foreground != .default && foreground == .default
            || previous.background != .default && background == .default
            || previous.underlineColor != .default && underlineColor == .default
    }
}
