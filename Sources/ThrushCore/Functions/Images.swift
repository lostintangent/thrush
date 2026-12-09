// Kitty's graphics protocol lets a program show a PNG, as toy shows avatars and pictures. The program sends an image
// once, with an id and a box of cells, then prints placeholders, text whose color names the image, so the image goes
// wherever its text does. The terminal keeps each PNG for the views to decode, and never decodes one itself.
// https://sw.kovidgoyal.net/kitty/graphics-protocol/

extension Terminal {
    /// A PNG a program sent, with the box of cells its placeholders show it in.
    package struct Image: Equatable, Sendable {
        package let id: UInt32
        /// Whether it arrived while the alternate buffer showed, which keeps it.
        let alternate: Bool
        package let png: [UInt8]
        /// Its size in pixels, from the PNG's header.
        package let width: Int
        package let height: Int
        /// Its box, in cells.
        package let columns: Int
        package let rows: Int
        /// A 64-bit FNV-1a hash of the PNG, which tells a renderer whether a texture it kept for the id is this
        /// picture, however often it starts over and whichever terminal it draws.
        package let version: UInt64

        /// What its texture costs, in decoded pixels of 4 bytes, as kitty and Ghostty count it.
        var cost: Int { width * height * 4 }
    }

    /// The images each buffer keeps, and the one whose chunks are still arriving.
    struct Images: Equatable, Sendable {
        /// 64 MiB of decoded pixels, twice what toy keeps to, so its own deletes always come first.
        static let pixelLimit = 64 << 20
        /// 32 MiB of PNG, so a replay that carries every image in base64 stays inside the protocol's 64 MiB.
        static let pngLimit = 32 << 20
        static let sideLimit = 10_000

        /// Both buffers' images, oldest first. An image arrives in the alternate buffer only while it shows, and goes
        /// when it does, so every normal image comes before every alternate one, and the first is the one to go.
        private(set) var kept: [Image] = []
        /// The command that started an image still arriving, and its PNG so far.
        private(set) var upload: (command: Command, png: [UInt8])?
        private var pixels = 0
        private var pngBytes = 0

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.kept == rhs.kept && lhs.upload?.command == rhs.upload?.command && lhs.upload?.png == rhs.upload?.png
        }

        /// The image with `id` in the normal or the alternate buffer.
        func image(_ id: UInt32, alternate: Bool) -> Image? {
            kept.first { $0.id == id && $0.alternate == alternate }
        }

        /// Performs a graphics command, its keys and then its base64 after a semicolon, while the alternate buffer
        /// shows or not. It sets `changed` when an image comes or goes, and returns what the program hears.
        mutating func perform(_ payload: [UInt8], alternate: Bool, changed: inout Bool) -> [UInt8] {
            let semicolon = payload.firstIndex(of: UInt8(ascii: ";")) ?? payload.endIndex
            let command = Command(payload[..<semicolon])
            let base64 = min(semicolon + 1, payload.endIndex)
            // A feature query asks what Thrush supports, and leaves an upload arriving.
            if command.action == UInt8(ascii: "q"), command.feature != 0 { return command.featureAnswer }
            let bytes = Base64.decode(payload, from: base64)
            // Only the first chunk names an action, so a command without one continues an upload.
            if !command.namesAction, var upload {
                self.upload = nil
                guard let chunk = bytes else { return upload.command.answer("EINVAL:not base64") }
                upload.png += chunk
                guard upload.png.count <= Self.pngLimit else { return upload.command.answer("ENOSPC:too large") }
                if command.more {
                    self.upload = upload
                    return []
                }
                return load(upload.png, for: upload.command, alternate: alternate, changed: &changed)
            }
            // Any other command ends an upload that hasn't finished.
            upload = nil
            switch command.action {
            case UInt8(ascii: "T"), UInt8(ascii: "q"):
                if let problem = command.problem { return command.answer("EINVAL:" + problem) }
                guard let png = bytes else { return command.answer("EINVAL:not base64") }
                if command.more {
                    upload = (command, png)
                    return []
                }
                return load(png, for: command, alternate: alternate, changed: &changed)
            case UInt8(ascii: "d"):
                guard command.delete == UInt8(ascii: "i") || command.delete == UInt8(ascii: "I"), command.id != 0 else {
                    return command.answer("EINVAL:unsupported deletion")
                }
                changed = remove(command.id, alternate: alternate)
                return []
            default:
                return command.answer("EINVAL:unsupported action")
            }
        }

        /// Keeps the image a `T` command finished sending, or only checks it for a query.
        private mutating func load(_ png: [UInt8], for command: Command, alternate: Bool,
                                   changed: inout Bool) -> [UInt8] {
            guard let (width, height) = Self.size(ofPNG: png) else { return command.answer("EBADPNG:not a PNG") }
            guard width <= Self.sideLimit, height <= Self.sideLimit, width * height * 4 <= Self.pixelLimit,
                  png.count <= Self.pngLimit else { return command.answer("ENOSPC:too large") }
            guard command.action == UInt8(ascii: "T") else { return command.answer("OK") }
            let version = png.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
            let image = Image(id: command.id, alternate: alternate, png: png, width: width, height: height,
                              columns: command.columns, rows: command.rows, version: version)
            remove(command.id, alternate: alternate)
            while pixels + image.cost > Self.pixelLimit || pngBytes + png.count > Self.pngLimit, let oldest = kept.first {
                remove(oldest.id, alternate: oldest.alternate)
            }
            kept.append(image)
            pixels += image.cost
            pngBytes += png.count
            changed = true
            return command.answer("OK")
        }

        @discardableResult
        private mutating func remove(_ id: UInt32, alternate: Bool) -> Bool {
            guard let index = kept.firstIndex(where: { $0.id == id && $0.alternate == alternate }) else { return false }
            let image = kept.remove(at: index)
            pixels -= image.cost
            pngBytes -= image.png.count
            return true
        }

        /// The alternate buffer's images go when a program leaves it, as its cells do.
        mutating func leaveAlternate() {
            while let last = kept.last, last.alternate { remove(last.id, alternate: true) }
        }

        /// A reader's copy draws only the images, so it lets an upload go rather than share it with the live
        /// terminal, whose next chunk would copy it whole.
        mutating func keepForReading() {
            if upload != nil { upload = nil }
        }

        /// A PNG starts with its signature and then its header, which holds its width and height.
        static func size(ofPNG png: [UInt8]) -> (width: Int, height: Int)? {
            let start: [UInt8] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]
            guard png.count >= 24, png[..<16].elementsEqual(start) else { return nil }
            func number(at index: Int) -> Int {
                png[index..<index + 4].reduce(0) { $0 << 8 | Int($1) }
            }
            let (width, height) = (number(at: 16), number(at: 20))
            return width > 0 && height > 0 ? (width, height) : nil
        }

        // MARK: Replay

        /// The commands that send a buffer's images again, oldest first, which the client answers nothing.
        func replay(alternate: Bool) -> String {
            var output: [UInt8] = []
            for image in kept where image.alternate == alternate {
                var command = Command()
                (command.action, command.placeholder, command.format, command.quiet) = (UInt8(ascii: "T"), true, 100, 2)
                (command.id, command.columns, command.rows) = (image.id, image.columns, image.rows)
                Self.send(image.png, for: command, finishing: true, to: &output)
            }
            return String(decoding: output, as: UTF8.self)
        }

        /// The commands that send the upload still arriving as far as it got, so the next live chunk continues it.
        var replayedUpload: String {
            guard let upload else { return "" }
            var output: [UInt8] = []
            Self.send(upload.png, for: upload.command, finishing: false, to: &output)
            return String(decoding: output, as: UTF8.self)
        }

        /// Sends a PNG in chunks of 4,096 characters of base64, as the spec asks, with the command's keys in the first.
        private static func send(_ png: [UInt8], for command: Command, finishing: Bool, to output: inout [UInt8]) {
            var start = 0
            repeat {
                let end = min(png.count, start + 3072)
                output += "\u{1b}_G".utf8
                if start == 0 { output += command.keys.utf8 }
                output += (end < png.count || !finishing ? "m=1;" : "m=0;").utf8
                Base64.encode(png[start..<end], into: &output)
                output += "\u{1b}\\".utf8
                start = end
            } while start < png.count
        }
    }
}

extension Terminal.Images {
    /// A graphics command's keys, each a letter with a number or a letter for its value. A key Thrush doesn't read is
    /// left out, and a value it doesn't take is a problem the command answers.
    struct Command: Equatable, Sendable {
        var action = UInt8(ascii: "t")
        var namesAction = false
        var quiet = 0
        var id: UInt32 = 0
        var format = 32
        var medium = UInt8(ascii: "d")
        var placeholder = false
        var columns = 0
        var rows = 0
        var more = false
        var delete = UInt8(ascii: "a")
        /// The action a feature query asks about.
        var feature: UInt8 = 0
        /// Whether it sets a key that asks for what Thrush doesn't do, such as compression, a placement id, an
        /// image number or a placement relative to another.
        var unsupported = false

        init() {}

        init(_ keys: ArraySlice<UInt8>) {
            var index = keys.startIndex
            while index < keys.endIndex {
                let end = keys[index...].firstIndex(of: UInt8(ascii: ",")) ?? keys.endIndex
                let pair = keys[index..<end]
                index = end + 1
                guard pair.count >= 3, pair[pair.startIndex + 1] == UInt8(ascii: "=") else {
                    unsupported = true
                    continue
                }
                let value = pair.dropFirst(2)
                let letter = value.count == 1 ? value[value.startIndex] : 0
                // An id takes 32 bits, so a number takes 64, even where `Int` has 32, and its ten digits can't
                // overflow. Any other key's number stops at 65,535, which keeps a box's pixels inside 32 bits too.
                var number: UInt64? = value.count <= 10 ? 0 : nil
                for digit in value {
                    guard let total = number, (0x30...0x39).contains(digit) else {
                        number = nil
                        break
                    }
                    number = total &* 10 &+ UInt64(digit &- 0x30)
                }
                let small = Int(min(number ?? 0, 0xffff))
                switch pair[pair.startIndex] {
                case UInt8(ascii: "a"): (action, namesAction) = (letter, true)
                case UInt8(ascii: "q"): quiet = small
                case UInt8(ascii: "i"):
                    guard let number, let number = UInt32(exactly: number) else { unsupported = true; continue }
                    id = number
                case UInt8(ascii: "f"): format = small
                case UInt8(ascii: "t"): medium = letter
                case UInt8(ascii: "U"): placeholder = number == 1
                case UInt8(ascii: "c"): columns = small
                case UInt8(ascii: "r"): rows = small
                case UInt8(ascii: "m"): more = number == 1
                case UInt8(ascii: "d"): delete = letter
                case UInt8(ascii: "e"): feature = letter
                case UInt8(ascii: "o"), UInt8(ascii: "p"), UInt8(ascii: "I"), UInt8(ascii: "P"), UInt8(ascii: "Q"):
                    unsupported = true
                default: break
                }
            }
        }

        /// What keeps Thrush from performing a `T` or a query, if anything does. A `T` places its image only for
        /// placeholders, in a box of at least one cell.
        var problem: String? {
            if unsupported || medium != UInt8(ascii: "d") { return "unsupported key" }
            if format != 100 { return "only PNG" }
            guard action == UInt8(ascii: "T") else { return nil }
            if !placeholder { return "only Unicode placeholders" }
            if id == 0 || columns < 1 || rows < 1 { return "an id, columns and rows are needed" }
            return nil
        }

        /// A feature query's answer, `e` and the keys it asks about that Thrush takes for its action, which are
        /// `U=1`, `f=100`, `c` and `r` for `T`. Keys at their defaults go unsaid.
        var featureAnswer: [UInt8] {
            guard id != 0 else { return [] }
            var keys = "i=" + String(id)
            if feature == UInt8(ascii: "T") {
                keys += ",e=T"
                if placeholder { keys += ",U=1" }
                if format == 100 { keys += ",f=100" }
                if columns > 0 { keys += ",c=" + String(columns) }
                if rows > 0 { keys += ",r=" + String(rows) }
            }
            return Array(("\u{1b}_G" + keys + ";OK\u{1b}\\").utf8)
        }

        /// The answer `message` makes, which a command without an id never hears, `q=1` quiets when it's OK and
        /// `q=2` always quiets.
        func answer(_ message: String) -> [UInt8] {
            // String's `==` compares canonical equivalence, which Embedded Swift can't link, so this compares bytes.
            guard id != 0, quiet < (message.utf8.elementsEqual("OK".utf8) ? 1 : 2) else { return [] }
            return Array(("\u{1b}_Gi=" + String(id) + ";" + message + "\u{1b}\\").utf8)
        }

        /// The keys that start the command again, ending with a comma for the chunk's `m`.
        var keys: String {
            var keys = "a=" + String(UnicodeScalar(action)) + ",f=" + String(format) + ",q=" + String(quiet)
            if id != 0 { keys += ",i=" + String(id) }
            if placeholder { keys += ",U=1" }
            if columns > 0 { keys += ",c=" + String(columns) }
            if rows > 0 { keys += ",r=" + String(rows) }
            return keys + ","
        }
    }
}
