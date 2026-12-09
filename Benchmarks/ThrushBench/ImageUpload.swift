import Dispatch
import Foundation
import Synchronization
import ThrushCore

/// Toy sends a conversation's avatars and pictures with kitty's graphics protocol as it loads, each PNG once in base64
/// chunks of 4,096 characters between lines of text, and the client takes a reader's copy of the terminal after every
/// 4 KB read, as it does for each read it hands a view. Every PNG must arrive whole. The report gives the receive
/// rate over the writes and copies, the p50 and p95 for one chunk, and the fewest instructions a pass retired.
struct ImageUpload: Encodable {
    let grid: BenchmarkGrid
    let images: Int
    let pngBytes: Int
    let sentBytes: Int
    let chunkBytes: Int
    let measuredPasses: Int
    let receiveMiBPerSecond: Double
    let chunkTime: Timing
    /// Absent where the processor doesn't count instructions for the process.
    let instructions: UInt64?

    static func measure() throws -> ImageUpload {
        let grid = BenchmarkGrid.desktop
        // Twelve avatars of 9 KB in boxes of 4 × 2 cells, and four pictures of 240 KB in boxes of 40 × 12.
        let sizes = Array(repeating: (side: 128, bytes: 9_000, columns: 4, rows: 2), count: 12)
            + Array(repeating: (side: 800, bytes: 240_000, columns: 40, rows: 12), count: 4)
        let pngs = sizes.indices.map { png(width: sizes[$0].side, height: sizes[$0].side * 3 / 5, bytes: sizes[$0].bytes,
                                           seed: UInt64($0)) }
        var bytes: [UInt8] = []
        for (index, size) in sizes.enumerated() {
            bytes += transmission(pngs[index], id: UInt32(index + 1), columns: size.columns, rows: size.rows)
            bytes += Array("\u{1b}[1m@user\(index % 4)\u{1b}[0m sent a picture of the build\r\n".utf8)
        }
        let chunkSize = 4096
        let chunks = stride(from: 0, to: bytes.count, by: chunkSize).map { bytes[$0..<min(bytes.count, $0 + chunkSize)] }

        let measured = 5
        var samples: [UInt64] = [], elapsed: UInt64 = 0, fewest = UInt64.max
        for pass in 0...measured {
            var terminal = Terminal(size: grid.size)
            let mailbox = Mutex<Terminal?>(nil)
            let before = instructionsRetired()
            for chunk in chunks {
                let start = DispatchTime.now().uptimeNanoseconds
                _ = terminal.write(chunk)
                mailbox.withLock { $0 = terminal.snapshot() }
                let time = DispatchTime.now().uptimeNanoseconds - start
                if pass > 0 {
                    samples.append(time)
                    elapsed += time
                }
            }
            if pass > 0, let before, let after = instructionsRetired() { fewest = min(fewest, after - before) }
            guard pngs.indices.allSatisfy({ terminal.image(UInt32($0 + 1))?.png == pngs[$0] }),
                  mailbox.withLock({ $0?.generation }) == terminal.generation else {
                throw BenchmarkError("Each of the \(pngs.count) PNGs must arrive whole.")
            }
        }
        return ImageUpload(grid: grid, images: pngs.count, pngBytes: pngs.reduce(0) { $0 + $1.count },
                           sentBytes: bytes.count, chunkBytes: chunkSize, measuredPasses: measured,
                           receiveMiBPerSecond: mebibytesPerSecond(bytes.count * measured, in: elapsed),
                           chunkTime: Timing(samples), instructions: fewest == .max ? nil : fewest)
    }

    /// A conversation in `grid`, each message beside its sender's avatar, four in all, with a picture of 40 × 12 cells
    /// beside the text of the screen's middle rows.
    static func conversation(_ grid: BenchmarkGrid) -> Terminal {
        var terminal = Terminal(size: grid.size)
        var output: [UInt8] = []
        for id: UInt32 in 1...4 { output += transmission(png(width: 128, height: 128, bytes: 9_000, seed: UInt64(id)),
                                                         id: id, columns: 4, rows: 2) }
        output += transmission(png(width: 800, height: 480, bytes: 240_000, seed: 5), id: 5, columns: 40, rows: 12)
        var text = ""
        for row in 0..<grid.rows {
            text += "\u{1b}[\(row + 1);1H"
            let message = row / 4, line = row % 4
            text += line < 2 ? placeholders(of: UInt32(message % 4 + 1), row: line, columns: 4) : "    "
            text += " " + (line == 0 ? "\u{1b}[1m@user\(message % 4)\u{1b}[0m " : "")
                + "the build passed on the \(row)th try, and the screenshots show the new view"
            if (24..<36).contains(row) { text += "\u{1b}[\(row + 1);120H" + placeholders(of: 5, row: row - 24, columns: 40) }
        }
        _ = terminal.write(output + Array(text.utf8))
        return terminal
    }

    /// One row of the cells that show image `id` as toy prints them, each U+10EEEE with marks for its row and column
    /// in the image's box, in the ink that names the image.
    static func placeholders(of id: UInt32, row: Int, columns: Int) -> String {
        var cells = String.UnicodeScalarView()
        for column in 0..<columns {
            cells += [Unicode.Scalar(0x10EEEE)!, Unicode.Scalar(marks[row])!, Unicode.Scalar(marks[column])!]
        }
        return "\u{1b}[38;2;\(id >> 16 & 0xff);\(id >> 8 & 0xff);\(id & 0xff)m" + String(cells) + "\u{1b}[39m"
    }

    /// The first 40 marks of kitty's rowcolumn-diacritics.txt, each counting its place.
    private static let marks: [UInt32] = [
        0x0305, 0x030D, 0x030E, 0x0310, 0x0312, 0x033D, 0x033E, 0x033F, 0x0346, 0x034A, 0x034B, 0x034C, 0x0350,
        0x0351, 0x0352, 0x0357, 0x035B, 0x0363, 0x0364, 0x0365, 0x0366, 0x0367, 0x0368, 0x0369, 0x036A, 0x036B,
        0x036C, 0x036D, 0x036E, 0x036F, 0x0483, 0x0484, 0x0485, 0x0486, 0x0487, 0x0592, 0x0593, 0x0594, 0x0595,
        0x0597,
    ]

    /// What toy sends to show `png` in a box of cells, with Unicode placeholders and quiet whatever happens.
    static func transmission(_ png: [UInt8], id: UInt32, columns: Int, rows: Int) -> [UInt8] {
        let encoded = Array(Data(png).base64EncodedString().utf8)
        var output: [UInt8] = [], start = 0
        repeat {
            let end = min(encoded.count, start + 4096)
            output += Array("\u{1b}_G".utf8)
            if start == 0 { output += Array("a=T,U=1,f=100,q=2,i=\(id),c=\(columns),r=\(rows),".utf8) }
            output += Array((end < encoded.count ? "m=1;" : "m=0;").utf8) + encoded[start..<end] + Array("\u{1b}\\".utf8)
            start = end
        } while start < encoded.count
        return output
    }

    /// `bytes` of a PNG `width` × `height` pixels: its signature and header, which are all a terminal reads, then
    /// noise from `seed` that stands for its compressed pixels.
    static func png(width: Int, height: Int, bytes: Int, seed: UInt64) -> [UInt8] {
        let size = [width, height].flatMap { side in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: side >> $0) } }
        var png: [UInt8] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]
            + size + [8, 6, 0, 0, 0]
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        while png.count < bytes {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            png.append(UInt8(truncatingIfNeeded: state >> 56))
        }
        return png
    }
}
