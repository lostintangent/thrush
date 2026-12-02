extension Terminal {
    /// A 94-character set that replaces some printable ASCII characters.
    enum CharacterSet: Hashable, Sendable {
        case ascii, lineDrawing

        /// The final byte of the SCS sequence that designates the set.
        init?(final: UInt8) {
            switch Unicode.Scalar(final) {
            case "B": self = .ascii
            case "0": self = .lineDrawing
            default: return nil
            }
        }

        /// Line drawing replaces each character from ` through ~, in order. Everything else prints as it is.
        func translate(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
            guard self == .lineDrawing else { return scalar }
            let index = Int(scalar.value) - 0x60
            return Self.lineDrawingGlyphs.indices.contains(index) ? Self.lineDrawingGlyphs[index] : scalar
        }

        /// The character that prints as `scalar` in this set, if there is one.
        func source(of scalar: Unicode.Scalar) -> Unicode.Scalar? {
            if translate(scalar) == scalar { return scalar }
            return (0x20...0x7e as ClosedRange<UInt8>).lazy.map(Unicode.Scalar.init).first { translate($0) == scalar }
        }

        private static let lineDrawingGlyphs = Array("◆▒␉␌␍␊°±␤␋┘┐┌└┼⎺⎻─⎼⎽├┤┴┬│≤≥π≠£·".unicodeScalars)
    }

    /// The ISO 2022 graphic sets that redraw printable ASCII. A program designates a set into one of
    /// four slots, G0 to G3, then invokes a slot to print with it. Most programs only put DEC line
    /// drawing in G0 or G1 to draw boxes.
    struct CharacterSets: Sendable {
        private(set) var slots: InlineArray<4, CharacterSet> = .init(repeating: .ascii)
        private(set) var invoked = 0
        /// The set that prints. Restoring a saved cursor replaces it until the next shift or designation.
        var active = CharacterSet.ascii

        /// SCS puts a set in a slot. It prints at once if that slot is the one invoked.
        mutating func designate(_ set: CharacterSet, slot: Int) {
            slots[slot] = set
            if slot == invoked { active = set }
        }

        /// SI, SO and the locking shifts choose the slot that prints.
        mutating func invoke(_ slot: Int) {
            invoked = slot
            active = slots[slot]
        }
    }
}
