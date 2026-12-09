// Turns shell output into text and named control functions, across reads that can end anywhere,
// even inside a character or a sequence. It's the only code that knows the wire grammar, and it
// knows nothing about what a function does.

/// Reads bytes as text to print and control functions to perform.
struct Parser: Sendable {
    /// What the parser read: text to print or a function to perform.
    enum Token {
        case text(Text)
        case function(ControlFunction)
    }

    /// Printable text, either a run of ASCII in the chunk or glyphs decoded into ``glyphs``.
    enum Text {
        case ascii(Range<Int>)
        case glyphs(count: Int)
    }

    private static let escape: UInt8 = 0x1b
    private static let delete: UInt8 = 0x7f

    /// The last control sequence's parameters. A whole header is read from the chunk it arrived in, and
    /// its readers are mutating, so reading one never copies them.
    var parameters = Parameters()
    /// The last control string's payload.
    private(set) var payload = Payload()
    /// The glyphs behind the last `.glyphs(count:)`, each a scalar with the flag for its width.
    private(set) var glyphs = InlineArray<64, UInt32>(repeating: 0)

    // Reading the lazy static calls out to `swift_once` for tens of milliseconds after its first use.
    let transitions = Self.transitions
    private(set) var state = State.ground
    /// A character the last read ended partway through.
    private(set) var scanner = TextScanner()
    /// The sequence's private marker and intermediates, packed in wire order.
    private(set) var collected: UInt32 = 0
    /// The number naming the OSC being read, or -1 before its first digit.
    private(set) var oscIdentifier = -1

    /// Forgets a sequence still arriving, as a reader's copy does. The copy never parses, so it lets go of the sequence's
    /// bytes rather than share them with the live parser, whose next byte would copy them whole.
    mutating func returnToGround() {
        clear()
        payload = Payload()
        state = .ground
    }

    /// Reads from `index` to the next piece of text or the next complete function, and returns nil
    /// once the chunk is used up. Bytes that make neither, such as half a sequence, a string's text,
    /// DEL or an ignored sequence, are consumed on the way.
    @inline(__always)
    mutating func next(in bytes: Span<UInt8>, from index: inout Int) -> Token? {
        while index < bytes.count {
            let byte = bytes[index]
            // An ASCII byte ends any character left incomplete before it.
            if byte < 0x80, !scanner.isComplete { scanner = TextScanner() }
            if state == .ground {
                if TextScanner.isPrintableASCII(byte) {
                    let start = index
                    index = TextScanner.endOfASCII(in: bytes, from: start)
                    return .text(.ascii(start..<index))
                }
                if byte < 0x20, byte != Self.escape {
                    index += 1
                    return .function(ControlFunction(executing: byte))
                }
                if byte == Self.delete {
                    index += 1
                    continue
                }
                if byte >= 0x80 {
                    let (count, control) = scanner.decodeText(in: bytes, index: &index, into: &glyphs)
                    if count > 0 { return .text(.glyphs(count: count)) }
                    if let control, let function = read(control) { return .function(function) }
                    continue
                }
                if let function = readWholeSequence(in: bytes, from: &index) { return .function(function) }
            }
            if let function = readSequence(in: bytes, from: &index) { return .function(function) }
        }
        return nil
    }

    /// Reads a C1 control that came between pieces of text.
    private mutating func read(_ control: Unicode.Scalar) -> ControlFunction? {
        advance(transition(from: state, scalar: control.value), code: control.value)
    }

    /// Reads a sequence from `index` until it completes a function, ends without one or the chunk runs out.
    private mutating func readSequence(in bytes: Span<UInt8>, from index: inout Int) -> ControlFunction? {
        while index < bytes.count {
            let byte = bytes[index]
            var code = UInt32(byte)
            index += 1
            if byte < 0x80 {
                if !scanner.isComplete { scanner = TextScanner() }
                if TextScanner.isPrintableASCII(byte) {
                    switch state {
                    case .oscPayload, .dcsPayload, .apcPayload, .invalidOSC, .ignoredString:
                        // A string's printable text is read as a run, and kept only for a payload Thrush performs.
                        let start = index - 1
                        index = TextScanner.endOfASCII(in: bytes, from: index)
                        if state != .invalidOSC, state != .ignoredString { payload.append(bytes.extracting(start..<index)) }
                        continue
                    default: break
                    }
                }
            } else {
                // Inside a sequence other bytes decode to scalars, and every scalar past the C1 controls reads alike.
                guard let scalar = scanner.decode(byte), scalar != TextScanner.byteOrderMark else { continue }
                code = scalar.value
            }
            if let function = advance(transition(from: state, scalar: code), code: code) { return function }
            if state == .ground { return nil }
        }
        return nil
    }

    /// Reads a control sequence that arrived whole, with no more than a private marker, digits, colons and
    /// semicolons before its final byte, in one pass, and lends its header from the chunk rather than copying
    /// it. Any other sequence is left started for the state machine to finish.
    @inline(__always)
    private mutating func readWholeSequence(in bytes: Span<UInt8>, from index: inout Int) -> ControlFunction? {
        guard bytes.count - index >= 3, bytes[index] == Self.escape, bytes[index + 1] == UInt8(ascii: "[") else { return nil }
        let marker = Self.isPrivateMarker(bytes[index + 2]) ? bytes[index + 2] : 0
        let start = marker == 0 ? index + 2 : index + 3
        index = Self.endOfParameters(in: bytes, from: start)
        if index < bytes.count, Self.isFinal(bytes[index]) {
            let function = UInt32(marker) << 8 | UInt32(bytes[index])
            parameters.lend(start..<index)
            index += 1
            // SGR, the most common function, skips the lookup that names the others.
            return function == Self.graphicRendition ? .csi(.graphicRendition) : ControlFunction(csi: function)
        }
        clear()
        collected = UInt32(marker)
        state = start < index || marker != 0 ? .csiParameters : .csiEntry
        for position in start..<index { parameters.append(bytes[position]) }
        return nil
    }

    private static let graphicRendition = ControlFunction.CSI.graphicRendition.rawValue

    /// `<`, `=`, `>` or `?`, which may open a header to select a private function.
    private static func isPrivateMarker(_ byte: UInt8) -> Bool { (0x3C...0x3F).contains(byte) }

    /// Digits, colons and semicolons.
    private static func isParameter(_ byte: UInt8) -> Bool { (0x30...0x3B).contains(byte) }

    /// The index after the run of parameter bytes that starts at `start`.
    @inline(never)
    private static func endOfParameters(in bytes: Span<UInt8>, from start: Int) -> Int {
        // Checking the start once takes the bounds check's sign test out of the loop.
        precondition(start >= 0)
        var end = start
        while end < bytes.count, isParameter(bytes[end]) { end += 1 }
        return end
    }

    /// The final byte of a CSI or escape sequence, from `@` to `~`.
    private static func isFinal(_ byte: UInt8) -> Bool { (0x40...0x7E).contains(byte) }

    /// Takes one step of the state machine, and returns the function the step completes, if any.
    @inline(__always)
    private mutating func advance(_ transition: Transition, code: UInt32) -> ControlFunction? {
        let previous = state
        state = transition.nextState
        // Operations that read a byte are reachable only for single-byte code points.
        let byte = UInt8(truncatingIfNeeded: code)
        switch transition.operation {
        case .ignore: break
        case .execute: return ControlFunction(executing: byte)
        case .clear: clear()
        case .collect: collected = collected << 8 | code
        case .parameter: parameters.append(byte)
        case .escapeFinal: return ControlFunction(escape: collected << 8 | code)
        case .controlFinal: return ControlFunction(csi: collected << 8 | code)
        case .startDCS: payload.start(ControlFunction.DCS(rawValue: collected << 8 | code).map(ControlFunction.dcs))
        case .oscDigit:
            let digit = Int(code - 0x30)
            if oscIdentifier <= (Int.max - digit) / 10 {
                oscIdentifier = max(0, oscIdentifier) * 10 + digit
            } else {
                state = .invalidOSC
            }
        case .startOSC: payload.start(ControlFunction.OSC(rawValue: oscIdentifier).map(ControlFunction.osc))
        case .startAPC: payload.start(ControlFunction.APC(rawValue: byte).map(ControlFunction.apc))
        case .put: payload.append(code)
        case .finish:
            // An OSC can end right after its number, with an empty payload.
            if previous == .oscIdentifier { payload.start(ControlFunction.OSC(rawValue: oscIdentifier).map(ControlFunction.osc)) }
            clear()
            return payload.function ?? .unsupported
        case .cancel:
            clear()
            return .unsupported
        }
        return nil
    }

    /// Forgets the last sequence's header, as each new sequence starts.
    private mutating func clear() {
        collected = 0
        oscIdentifier = -1
        parameters.removeAll()
    }
}

extension Parser {
    /// An unfinished control equivalent to the one the last read ended inside. A replay ends with it, and
    /// with the scanner's, so the next live byte completes the same function.
    var replayPrefix: String {
        let esc = "\u{1b}"
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: collected >> $0) }.filter { $0 != 0 }
        let prefix = String(decoding: bytes.filter { $0 >= 0x3c }, as: UTF8.self)
        let intermediates = String(decoding: bytes.filter { $0 < 0x3c }, as: UTF8.self)
        switch state {
        case .ground: return ""
        case .escape, .escapeIntermediate: return esc + intermediates
        case .csiEntry: return esc + "["
        case .dcsEntry: return esc + "P"
        case .csiParameters, .csiIntermediate, .dcsParameters, .dcsIntermediate:
            let introducer = state == .csiParameters || state == .csiIntermediate ? "[" : "P"
            return esc + introducer + prefix + parameters.description + intermediates
        case .csiIgnore: return esc + "[1?"
        case .oscIdentifier: return esc + "]" + (oscIdentifier < 0 ? "" : String(oscIdentifier))
        case .oscPayload:
            guard payload.function != nil else { return esc + "]999;" }
            return esc + "]" + String(oscIdentifier) + ";" + payload.text
        case .invalidOSC: return esc + "]!"
        case .dcsPayload:
            // The function's intermediate and final byte start the payload read so far.
            guard case .dcs(let function)? = payload.function else { return esc + "Pq" }
            let bytes = [8, 0].map { UInt8(truncatingIfNeeded: function.rawValue >> $0) }
            return esc + "P" + String(decoding: bytes, as: UTF8.self) + payload.text
        // SOS reaches the ignored string directly, where an APC would read its next byte as its name.
        case .ignoredString: return esc + "X"
        case .apcEntry: return esc + "_"
        case .apcPayload:
            // A payload past the limit is dropped, and the DCS that's ignored the same way ends the same way.
            guard case .apc(let function)? = payload.function else { return esc + "Pq" }
            return esc + "_" + String(UnicodeScalar(function.rawValue)) + payload.text
        }
    }
}
