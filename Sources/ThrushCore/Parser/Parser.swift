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

    /// What the next byte continues: text, a sequence's header the last read ended inside, or a string's text.
    enum State {
        case ground, header, oscText, stringText
    }

    /// What a header says. A header runs from a sequence's ESC to its final byte, or to the text of a string.
    private enum Header {
        /// An escape or control sequence, which is all header. One whose bytes come out of order names no function.
        case function(ControlFunction?, parameters: Range<Int>)
        /// A string, with the function its text is for. One without a function is ignored, text and all.
        case string(ControlFunction?, isOSC: Bool)
    }

    private static let escape: UInt8 = 0x1b
    private static let delete: UInt8 = 0x7f
    /// The longest header Thrush reads. A longer one is ignored.
    private static let limit = 512

    private(set) var state = State.ground
    /// The header the last read ended inside, from its ESC. A C1 introducer is kept as its ESC form.
    private var unfinishedHeader: [UInt8] = []
    /// The last control sequence's parameters.
    private(set) var parameters = Parameters()
    /// The last string's text and function.
    private(set) var payload = Payload()
    /// The glyphs behind the last `.glyphs(count:)`, each a scalar with the flag for its width.
    private(set) var glyphs = InlineArray<64, UInt32>(repeating: 0)
    /// A character the last read ended partway through.
    private(set) var scanner = TextScanner()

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
                    if let control, let function = readControl(control.value) { return .function(function) }
                    continue
                }
                if let function = readControlSequence(in: bytes, from: &index) { return .function(function) }
            }
            if let function = readSequence(in: bytes, from: &index) { return .function(function) }
        }
        return nil
    }

    /// Reads a control sequence with no more than a private marker and parameters before its final byte, as nearly
    /// all have, in one inlined pass. `readSequence` reads any other sequence, and one the chunk cuts short.
    @inline(__always)
    private mutating func readControlSequence(in bytes: Span<UInt8>, from index: inout Int) -> ControlFunction? {
        guard bytes.count - index >= 3, bytes[index + 1] == UInt8(ascii: "[") else { return nil }
        let marker = Self.isPrivateMarker(bytes[index + 2]) ? bytes[index + 2] : 0
        let start = marker == 0 ? index + 2 : index + 3
        let end = Self.endOfParameters(in: bytes, from: start)
        guard end < bytes.count, 0x40...0x7E ~= bytes[end], end - index < Self.limit else { return nil }
        parameters.lend(start..<end)
        index = end + 1
        let function = UInt32(marker) << 8 | UInt32(bytes[end])
        // SGR, the most common function, skips the lookup that names the others.
        return function == Self.graphicRendition ? .csi(.graphicRendition) : ControlFunction(csi: function)
    }

    private static let graphicRendition = ControlFunction.CSI.graphicRendition.rawValue

    /// `<`, `=`, `>` or `?`, which may come before the parameters to select a private function.
    private static func isPrivateMarker(_ byte: UInt8) -> Bool { 0x3C...0x3F ~= byte }

    /// The index after the run of digits, colons and semicolons that starts at `start`.
    @inline(never)
    private static func endOfParameters(in bytes: Span<UInt8>, from start: Int) -> Int {
        // Checking the start once takes the bounds check's sign test out of the loop.
        precondition(start >= 0)
        var end = start
        while end < bytes.count, 0x30...0x3B ~= bytes[end] { end += 1 }
        return end
    }

    /// Reads the sequence at `index` until it completes a function, ends without one or the chunk runs out.
    private mutating func readSequence(in bytes: Span<UInt8>, from index: inout Int) -> ControlFunction? {
        if state == .ground {
            let start = index
            if let header = Self.header(in: bytes, from: &index), index - start <= Self.limit {
                if case .function(_, let range) = header { parameters.lend(range) }
                let function = finish(header)
                if state == .ground { return function }
            } else {
                // A header the chunk or a control cuts short, or one past the limit, is kept a byte at a time.
                startHeader()
                index = start + 1
            }
        }
        while index < bytes.count {
            let byte = bytes[index]
            var scalar = UInt32(byte)
            if byte < 0x80 {
                if !scanner.isComplete { scanner = TextScanner() }
                // ESC ends any sequence, and starts the next one from the ground.
                if byte == Self.escape { return endSequence() }
                if state != .header, TextScanner.isPrintableASCII(byte) {
                    let start = index
                    index = TextScanner.endOfASCII(in: bytes, from: start)
                    payload.append(bytes.extracting(start..<index))
                    continue
                }
                index += 1
            } else {
                index += 1
                guard let decoded = scanner.decode(byte), decoded != TextScanner.byteOrderMark else { continue }
                scalar = decoded.value
            }
            let isControl = scalar < 0x20 || 0x80...0x9F ~= scalar
            if let function = isControl ? readControl(scalar) : read(scalar) { return function }
            if state == .ground { return nil }
        }
        return nil
    }

    /// Reads the header that starts with the ESC at `index`, and moves past it. It's nil when the bytes run out, or a
    /// control or a character past ASCII comes, before the header is whole.
    private static func header(in bytes: Span<UInt8>, from index: inout Int) -> Header? {
        guard bytes.count - index >= 2 else { return nil }
        let introducer = bytes[index + 1]
        index += 2
        switch introducer {
        case UInt8(ascii: "["), UInt8(ascii: "P"):
            // A private marker, parameters, intermediates and a final byte. All but the parameters name the function.
            var name: UInt32 = 0
            if index < bytes.count, isPrivateMarker(bytes[index]) {
                name = UInt32(bytes[index])
                index += 1
            }
            let parameters = index..<endOfParameters(in: bytes, from: index)
            index = parameters.upperBound
            var isOrdered = true
            while index < bytes.count, 0x20...0x7E ~= bytes[index] {
                let byte = bytes[index]
                index += 1
                name = name << 8 | UInt32(byte)
                if 0x30...0x3F ~= byte { isOrdered = false }
                if introducer == UInt8(ascii: "P"), byte >= 0x30 {
                    let function = ControlFunction.DCS(rawValue: name).map(ControlFunction.dcs) ?? .unsupported
                    return .string(isOrdered ? function : nil, isOSC: false)
                }
                if byte >= 0x40 {
                    return .function(isOrdered ? ControlFunction(csi: name) : nil, parameters: parameters)
                }
            }
            return nil
        case UInt8(ascii: "]"):
            // A number and a semicolon. An OSC without them is ignored.
            let digits = bytes.extracting(..<endOfParameters(in: bytes, from: index))
            let number = Parameters.number(in: digits, at: &index)
            guard index < bytes.count, 0x20...0x7F ~= bytes[index] else { return nil }
            index += 1
            return .string(bytes[index - 1] == UInt8(ascii: ";") ? osc(number) : nil, isOSC: true)
        case UInt8(ascii: "_"):
            // An APC is named by its first byte.
            guard index < bytes.count, 0x20...0x7F ~= bytes[index] else { return nil }
            index += 1
            return .string(ControlFunction.APC(rawValue: bytes[index - 1]).map(ControlFunction.apc), isOSC: false)
        case UInt8(ascii: "X"), UInt8(ascii: "^"):
            // SOS and PM name nothing.
            return .string(nil, isOSC: false)
        default:
            // Intermediates and a final byte.
            index -= 1
            var name: UInt32 = 0
            while index < bytes.count, 0x20...0x7E ~= bytes[index] {
                name = name << 8 | UInt32(bytes[index])
                index += 1
                if name & 0xFF >= 0x30 { return .function(ControlFunction(escape: name), parameters: index..<index) }
            }
            return nil
        }
    }

    /// The OSC a number names, which is unsupported when Thrush doesn't perform it.
    private static func osc(_ number: Int?) -> ControlFunction {
        number.flatMap(ControlFunction.OSC.init(rawValue:)).map(ControlFunction.osc) ?? .unsupported
    }

    /// Returns the function a whole header performs, or starts the string whose text follows it. An ignored header
    /// performs nothing, and its string's text is ignored too.
    private mutating func finish(_ header: Header, isIgnored: Bool = false) -> ControlFunction? {
        switch header {
        case .function(let function, _):
            state = .ground
            return isIgnored ? nil : function
        case .string(let function, let isOSC):
            payload.start(isIgnored ? nil : function)
            state = isOSC ? .oscText : .stringText
            return nil
        }
    }

    /// The byte that says what an unfinished header introduces, once it has come.
    private var introducer: UInt8? { state == .header && unfinishedHeader.count > 1 ? unfinishedHeader[1] : nil }

    /// Whether the unfinished header is longer than the limit, so it's ignored.
    private var isPastLimit: Bool { unfinishedHeader.count > Self.limit }

    /// Reads ASCII, DEL or a character past the C1 controls inside a sequence.
    private mutating func read(_ scalar: UInt32) -> ControlFunction? {
        guard state == .header else {
            if scalar != Self.delete { payload.append(scalar) }
            return nil
        }
        // An OSC or APC that starts with anything but its name is ignored. Any other header leaves out DEL, and a
        // character past ASCII breaks it off.
        if introducer != UInt8(ascii: "]"), introducer != UInt8(ascii: "_"), scalar >= Self.delete {
            if scalar > Self.delete { state = .ground }
            return nil
        }
        return readHeader(UInt8(min(scalar, UInt32(Self.delete))))
    }

    /// Starts keeping a header from its ESC, in the storage the last one left.
    private mutating func startHeader() {
        unfinishedHeader.removeAll(keepingCapacity: true)
        unfinishedHeader.append(Self.escape)
        state = .header
    }

    /// Adds a byte to the unfinished header, and reads the header once it's whole.
    private mutating func readHeader(_ byte: UInt8) -> ControlFunction? {
        // Past the limit a header stops growing, and each byte takes the place of the last, which is still enough to
        // tell where the header ends.
        if isPastLimit { unfinishedHeader[Self.limit] = byte } else { unfinishedHeader.append(byte) }
        // The header is read again from its ESC with each byte, which costs little since it's kept no longer than the
        // limit.
        var end = 0
        guard let header = Self.header(in: unfinishedHeader.span, from: &end) else { return nil }
        if case .function(_, let range) = header { parameters.store(unfinishedHeader[range]) }
        return finish(header, isIgnored: isPastLimit)
    }

    /// Reads a C0 or C1 control other than ESC inside a sequence.
    private mutating func readControl(_ control: UInt32) -> ControlFunction? {
        let isOSC = state == .oscText || introducer == UInt8(ascii: "]")
        switch control {
        case 0x18, 0x1A: // CAN and SUB cancel a sequence.
            state = .ground
            return .unsupported
        case 0x9C: return endSequence() // ST
        case 0x07 where isOSC: return endSequence() // BEL
        case 0x90, 0x98, 0x9B, 0x9D, 0x9E, 0x9F:
            // An introducer is ESC and a letter in one, so it starts a header with both. It cancels a string.
            let cancelled = endSequence()
            startHeader()
            _ = readHeader(UInt8(control - 0x40))
            return cancelled == nil ? nil : .unsupported
        case 0x80...0x9F:
            state = .ground
            return ControlFunction(executing: UInt8(control))
        default:
            // An escape or control sequence performs any other C0 at once. A string leaves it out, apart from a
            // DCS's text.
            if state == .stringText, case .dcs = payload.function { payload.append(control) }
            let isString = isOSC || introducer == UInt8(ascii: "P") || introducer == UInt8(ascii: "_")
            return state == .header && !isString ? ControlFunction(executing: UInt8(control)) : nil
        }
    }

    /// Ends the sequence being read, and returns its function when it's a string.
    private mutating func endSequence() -> ControlFunction? {
        defer { state = .ground }
        switch state {
        case .ground: return nil
        case .header:
            // An OSC can end right after its number, with no text.
            guard introducer == UInt8(ascii: "]") else { return nil }
            var index = 2
            payload.start(isPastLimit ? nil : Self.osc(Parameters.number(in: unfinishedHeader.span, at: &index)))
            return payload.function
        case .oscText, .stringText: return payload.function
        }
    }
}

extension Parser {
    /// The bytes of the sequence the last read ended inside, or ones that continue alike. A replay ends with them, and
    /// with the scanner's, so the next live byte completes the same function.
    var replayPrefix: [UInt8] {
        switch (state, payload.function) {
        case (.ground, _): []
        case (.header, _): unfinishedHeader
        case (_, .osc(let function)): Array("\u{1b}]\(function.rawValue);".utf8) + payload.bytes
        case (_, .dcs(let function)):
            Array("\u{1b}P".utf8) + [UInt8(function.rawValue >> 8), UInt8(function.rawValue & 0xFF)] + payload.bytes
        case (_, .apc(let function)): Array("\u{1b}_".utf8) + [function.rawValue] + payload.bytes
        // A string without a function keeps no text, and is ignored to its end.
        case (.oscText, let function): Array((function == nil ? "\u{1b}]!" : "\u{1b}]999;").utf8)
        case (.stringText, let function): Array((function == nil ? "\u{1b}X" : "\u{1b}Pq").utf8)
        }
    }
}
