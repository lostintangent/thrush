/// A cell of an image's box, as one of kitty's Unicode placeholders names it: U+10EEEE, whose foreground names the
/// image and whose combining marks name the cell's row and column in the box, as the emulator design's Images
/// describes. To the screen it's text, and only the viewport reads it as part of an image.
struct Placeholder {
    static let scalar: UInt32 = 0x10_EEEE

    /// The id of the image it shows, or 0 where its foreground names none.
    let image: UInt32
    let row: Int
    let column: Int
    /// The id's high byte, and the colors that let the placeholder after this one take it, with its row and column.
    private let high: UInt32
    private let foreground: Terminal.Color
    private let underline: Terminal.Color

    /// The placeholder in a cell whose `cluster` holds U+10EEEE and its marks, in `style`. Marks it leaves out come
    /// from `left`, the placeholder in the cell just before it, by the spec's three rules, and otherwise count 0.
    init(_ cluster: String?, style: Terminal.Style, after left: Placeholder?) {
        var given = 0, numbers = (row: 0, column: 0, high: 0)
        for mark in (cluster ?? "").unicodeScalars where mark.value != Self.scalar {
            guard given < 3, let number = Self.number(of: mark.value) else { break }
            switch given {
            case 0: numbers.row = number
            case 1: numbers.column = number
            default: numbers.high = number
            }
            given += 1
        }
        (foreground, underline) = (style.foreground, style.underlineColor)
        if given < 3, let left, left.foreground == foreground, left.underline == underline,
           given == 0 || left.row == numbers.row, given < 2 || left.column + 1 == numbers.column {
            if given == 0 { numbers.row = left.row }
            if given < 2 { numbers.column = left.column + 1 }
            numbers.high = Int(left.high)
        }
        (row, column, high) = (numbers.row, numbers.column, UInt32(numbers.high))
        switch foreground {
        case .default: image = 0
        case .indexed(let index): image = high << 24 | UInt32(index)
        case .rgb(let red, let green, let blue):
            image = high << 24 | UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue)
        }
    }

    /// The number a mark counts, its place in kitty's list of 297 combining marks above a character that no
    /// normalization folds into another, or nil for any other scalar.
    static func number(of mark: UInt32) -> Int? {
        var low = 0, high = marks.count
        while low < high {
            let middle = (low + high) / 2
            if marks[middle] < mark { low = middle + 1 } else { high = middle }
        }
        return low < marks.count && marks[low] == mark ? low : nil
    }

    /// kitty's `rowcolumn-diacritics.txt`, in order, so the first counts 0: each mark in ``markBytes``, with the mark
    /// in place of how far it is past the one before.
    static let marks: [UInt32] = {
        var marks: [UInt32] = [], number: UInt32 = 0
        for byte in markBytes {
            number = number << 7 | UInt32(byte & 127)
            guard byte < 128 else { continue }
            marks.append((marks.last ?? 0) + number)
            number = 0
        }
        return marks
    }()
}
