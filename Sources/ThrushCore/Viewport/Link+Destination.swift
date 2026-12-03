// Where a link goes, decided from its URI alone, since its text can say anything. The core reads a URI the
// way a browser does, and a URI that a browser and Foundation could read as different places is inert. The
// platform's own parser still has the last word: before anything opens, it must read the scheme and host the
// core read, which `agrees(scheme:host:)` checks.
//
// Everything here works on the URI's bytes, because comparing strings would link Unicode's tables.

extension Terminal.Link {
    package enum Destination: Equatable {
        /// An `http` or `https` page, which a click or tap opens.
        case web
        /// Any other scheme, such as `mailto`, `ssh` or an app's own. It can launch an app, so a click or tap
        /// shows the link's menu first.
        case app
        /// A path on the machine the program ran on, which is often not this device. The system would resolve
        /// the path here whatever the host, so Thrush offers it to copy and never opens it.
        case file(path: String)
        /// A URI that Thrush only copies: a `javascript` or `data` URI, a web URI without a host, or one
        /// without a scheme or that parsers could read differently.
        case inert

        package static func == (a: Self, b: Self) -> Bool {
            switch (a, b) {
            case (.web, .web), (.app, .app), (.inert, .inert): true
            case (.file(let a), .file(let b)): a.utf8.elementsEqual(b.utf8)
            default: false
            }
        }
    }

    package var destination: Destination { Reading(uri).destination }

    /// Whether a platform's parser that read `scheme` and `host` from the URI reads the place the core did.
    /// The parser may give a Unicode label as its punycode, or in another scheme than the web's as UTF-8
    /// escapes, and an IPv6 address in any form with the same value, with or without its brackets. But each
    /// label must stay a label, so a character that a parser maps to a dot or drops can't move the link to
    /// another host. When they differ, the link is inert.
    package func agrees(scheme: String?, host: String?) -> Bool {
        let reading = Reading(uri)
        guard let scheme, scheme.utf8.lazy.map(lowercased).elementsEqual(reading.scheme) else { return false }
        return reading.agrees(host: host)
    }

    /// What Copy Link puts on the pasteboard, or for a file link, what Copy Path does.
    package var copiedText: String {
        if case .file(let path) = destination { return path }
        return uri
    }

    /// The destination as menus, tooltips and VoiceOver show it. With `host`, the host a platform's parser read
    /// and ``agrees(scheme:host:)`` accepts, it names that host in place of the written one, so a Unicode name
    /// shows as the punycode that opens. Anything else outside visible ASCII shows as a percent escape, so
    /// direction overrides and lookalike letters can't disguise it, and so does an escaped delimiter, so
    /// `https://paypal.com%2F@evil.com` can't read as paypal.com. Escapes for the other visible ASCII characters
    /// read as what they stand for, so a path reads as the file it names. A long one keeps its start and end.
    package func displayedDestination(host: String?) -> String {
        let reading = Reading(uri)
        var uri = Array(uri.utf8)
        if let host, let written = reading.hostRange, reading.agrees(host: host) {
            var read = Array(host.utf8)
            if uri[written].first == UInt8(ascii: "["), read.first != UInt8(ascii: "[") {
                read = [UInt8(ascii: "[")] + read + [UInt8(ascii: "]")]
            }
            uri.replaceSubrange(written, with: read)
        }
        var text: [UInt8] = []
        var index = 0
        let digits = Array("0123456789ABCDEF".utf8)
        func escape(_ byte: UInt8) { text += [UInt8(ascii: "%"), digits[Int(byte >> 4)], digits[Int(byte & 15)]] }
        while index < uri.count {
            let byte = uri[index]
            if byte == UInt8(ascii: "%") {
                if index + 2 < uri.count, let high = hexValue(uri[index + 1]), let low = hexValue(uri[index + 2]) {
                    let decoded = high << 4 | low
                    if (0x21...0x7E).contains(decoded) && !"%:/?#[]@".utf8.contains(decoded) {
                        text.append(decoded)
                    } else {
                        text += uri[index...(index + 2)]
                    }
                    index += 3
                    continue
                }
                escape(byte)
            } else if (0x21...0x7E).contains(byte) {
                text.append(byte)
            } else {
                escape(byte)
            }
            index += 1
        }
        // The text is ASCII, so each byte is a character.
        let limit = 160
        guard text.count > limit else { return String(decoding: text, as: UTF8.self) }
        return String(decoding: text.prefix(limit * 2 / 3), as: UTF8.self) + "…"
            + String(decoding: text.suffix(limit / 3), as: UTF8.self)
    }
}

/// A URI read as a browser reads it: the scheme, then with `//`, an authority of an optional user, a host and
/// an optional port, then the rest. The host is kept as written, lowercased in ASCII, so a Unicode name or a
/// bracketed IPv6 address passes through for the platform's parser to make its own.
private struct Reading {
    var scheme: [UInt8] = []
    var host: [UInt8] = []
    /// Where the host sits in the URI's bytes.
    var hostRange: Range<Int>?
    var destination = Terminal.Link.Destination.inert

    init(_ uri: String) {
        // A control or a direction override can disguise where a URI goes, and browsers drop tabs and
        // newlines and read a backslash as a slash, where Foundation doesn't.
        guard !uri.unicodeScalars.contains(where: {
            $0.value < 0x20 || (0x7F...0x9F).contains($0.value) || $0 == "\\" || $0.isBidiControl
        }) else { return }
        let bytes = Array(uri.utf8)
        guard let colon = bytes.firstIndex(of: UInt8(ascii: ":")), colon > 0, isLetter(bytes[0]),
              bytes[..<colon].allSatisfy({ isLetter($0) || isDigit($0) || "+-.".utf8.contains($0) }) else { return }
        scheme = bytes[..<colon].map(lowercased)
        var rest = colon + 1
        if bytes[rest...].starts(with: "//".utf8) {
            let start = rest + 2
            let end = bytes[start...].firstIndex { "/?#".utf8.contains($0) } ?? bytes.endIndex
            let first = bytes[start..<end].lastIndex(of: UInt8(ascii: "@")).map { $0 + 1 } ?? start
            var last = bytes[first..<end].firstIndex(of: UInt8(ascii: ":")) ?? end
            if bytes[first..<end].first == UInt8(ascii: "[") {
                guard let close = bytes[first..<end].firstIndex(of: UInt8(ascii: "]")) else { return }
                last = close + 1
            }
            guard Self.isPort(bytes[last..<end]), Self.isHost(bytes[first..<last]) else { return }
            host = bytes[first..<last].map(lowercased)
            hostRange = first..<last
            rest = end
        }
        if scheme.elementsEqual("http".utf8) || scheme.elementsEqual("https".utf8) {
            if !host.isEmpty { destination = .web }
        } else if ["ftp", "ws", "wss"].contains(where: { scheme.elementsEqual($0.utf8) }) {
            // Browsers read a host after these schemes even without the slashes, where Foundation doesn't.
            if !host.isEmpty { destination = .app }
        } else if scheme.elementsEqual("file".utf8) {
            let end = bytes[rest...].firstIndex { $0 == UInt8(ascii: "?") || $0 == UInt8(ascii: "#") } ?? bytes.endIndex
            if let path = Self.decodedPath(bytes[rest..<end]) { destination = .file(path: path) }
        } else if !scheme.elementsEqual("javascript".utf8) && !scheme.elementsEqual("data".utf8) {
            destination = .app
        }
    }

    /// Whether `host`, as a platform's parser read it, names the host this reading found. A Unicode label must
    /// come back as punycode, which holds only letters, digits and hyphens, or outside the web as the label's
    /// UTF-8 escaped, as a browser writes the host of a scheme it doesn't know.
    func agrees(host: String?) -> Bool {
        guard destination != .inert else { return false }
        let read = (host ?? "").utf8.map(lowercased), expected = self.host
        if expected.first == UInt8(ascii: "[") {
            var address = read[...]
            if address.first == UInt8(ascii: "[") {
                guard address.last == UInt8(ascii: "]") else { return false }
                address = address.dropFirst().dropLast()
            }
            guard let pieces = Self.ipv6(address) else { return false }
            return pieces == Self.ipv6(expected.dropFirst().dropLast())
        }
        let labels = expected.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        let readLabels = read.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        guard labels.count == readLabels.count else { return false }
        return zip(labels, readLabels).allSatisfy { label, read in
            if label.allSatisfy({ $0 < 0x80 }) { return label.elementsEqual(read) }
            if read.starts(with: "xn--".utf8) {
                return read.allSatisfy { isLetter($0) || isDigit($0) || $0 == UInt8(ascii: "-") }
            }
            return destination == .app && percentDecoded(read).elementsEqual(label)
        }
    }

    /// Nothing, or a colon and a number a port can be.
    private static func isPort(_ text: ArraySlice<UInt8>) -> Bool {
        guard let colon = text.first else { return true }
        var value = 0
        for digit in text.dropFirst() {
            guard isDigit(digit) else { return false }
            value = value * 10 + Int(digit - UInt8(ascii: "0"))
            if value > 65_535 { return false }
        }
        return colon == UInt8(ascii: ":")
    }

    /// A bracketed IPv6 address, or a name of letters, digits, hyphens, dots and underscores, where the
    /// letters may be Unicode. A browser decodes a percent escape in a host and reads a name that ends in a
    /// number as an IPv4 address, so a host must hold no escape, and one that ends in a number must already be
    /// the dotted quad a browser would make of it. Only a name's last label may be empty, as in `example.com.`.
    private static func isHost(_ host: ArraySlice<UInt8>) -> Bool {
        if host.first == UInt8(ascii: "[") { return ipv6(host.dropFirst().dropLast()) != nil }
        guard !host.isEmpty else { return true }
        guard host.allSatisfy({ $0 >= 0x80 || isLetter($0) || isDigit($0) || "-._".utf8.contains($0) }) else {
            return false
        }
        var labels = host.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        if labels.count > 1, labels.last!.isEmpty { labels.removeLast() }
        guard labels.allSatisfy({ !$0.isEmpty }) else { return false }
        let last = labels.last!
        let hex = last.prefix(2).map(lowercased).elementsEqual("0x".utf8) && last.dropFirst(2).allSatisfy {
            hexValue($0) != nil
        }
        guard last.allSatisfy(isDigit) || hex else { return true }
        return dottedQuad(host) != nil
    }

    /// The four numbers of an IPv4 address as a browser writes it, each 0 to 255 without a leading zero.
    private static func dottedQuad(_ text: ArraySlice<UInt8>) -> [UInt8]? {
        let parts = text.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        let zero = UInt8(ascii: "0")
        guard parts.count == 4, parts.allSatisfy({ part in
            (1...3).contains(part.count) && part.allSatisfy(isDigit) && (part.count == 1 || part.first != zero)
                && part.reduce(0) { $0 * 10 + Int($1 - zero) } <= 255
        }) else { return nil }
        return parts.map { $0.reduce(UInt8(0)) { $0 * 10 + ($1 - zero) } }
    }

    /// The eight 16-bit pieces of an IPv6 address as a browser reads it: groups of one to four hex digits
    /// split by colons, where one `::` stands for one or more groups of zeros and a dotted quad may write the
    /// last two.
    private static func ipv6(_ text: ArraySlice<UInt8>) -> [UInt16]? {
        let colon = UInt8(ascii: ":")
        let gap = text.indices.first { text[$0] == colon && text[($0 + 1)...].first == colon }
        let head = gap.map { text[..<$0] } ?? text
        let tail = gap.map { text[($0 + 2)...] } ?? text[text.endIndex...]
        guard let front = ipv6Pieces(head, last: gap == nil), let back = ipv6Pieces(tail, last: true) else {
            return nil
        }
        let zeros = 8 - front.count - back.count
        guard gap == nil ? zeros == 0 : zeros >= 1 else { return nil }
        return front + Array(repeating: 0, count: zeros) + back
    }

    /// The pieces of colon-separated groups of an IPv6 address, where the `last` groups may end in a dotted quad.
    private static func ipv6Pieces(_ text: ArraySlice<UInt8>, last: Bool) -> [UInt16]? {
        guard !text.isEmpty else { return [] }
        let groups = text.split(separator: UInt8(ascii: ":"), omittingEmptySubsequences: false)
        var pieces: [UInt16] = []
        for (index, group) in groups.enumerated() {
            if last, index == groups.count - 1, group.contains(UInt8(ascii: ".")) {
                guard let quad = dottedQuad(group) else { return nil }
                pieces += [UInt16(quad[0]) << 8 | UInt16(quad[1]), UInt16(quad[2]) << 8 | UInt16(quad[3])]
                continue
            }
            guard (1...4).contains(group.count) else { return nil }
            var piece: UInt16 = 0
            for digit in group {
                guard let value = hexValue(digit) else { return nil }
                piece = piece << 4 | UInt16(value)
            }
            pieces.append(piece)
        }
        return pieces
    }

    /// A file URI's path with its escapes decoded, or `nil` when it's empty, isn't UTF-8 or holds a control,
    /// which pasting it into a shell could run as a command, or a direction override, which could disguise it.
    private static func decodedPath(_ text: ArraySlice<UInt8>) -> String? {
        let bytes = percentDecoded(text)
        let path = String(decoding: bytes, as: UTF8.self)
        guard !bytes.isEmpty, path.utf8.elementsEqual(bytes), !path.unicodeScalars.contains(where: {
            $0.value < 0x20 || (0x7F...0x9F).contains($0.value) || $0.isBidiControl
        }) else { return nil }
        return path
    }
}

/// `text` with each percent escape decoded to its byte.
private func percentDecoded(_ text: some Collection<UInt8>) -> [UInt8] {
    let text = Array(text)
    var bytes: [UInt8] = []
    var index = 0
    while index < text.count {
        if text[index] == UInt8(ascii: "%"), index + 2 < text.count,
           let high = hexValue(text[index + 1]), let low = hexValue(text[index + 2]) {
            bytes.append(high << 4 | low)
            index += 3
        } else {
            bytes.append(text[index])
            index += 1
        }
    }
    return bytes
}

extension Unicode.Scalar {
    /// The characters that override or isolate the direction of text around them, which can make a URI read
    /// in another order than it goes.
    fileprivate var isBidiControl: Bool {
        switch value {
        case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: true
        default: false
        }
    }
}

private func isLetter(_ byte: UInt8) -> Bool { (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte | 0x20) }

private func isDigit(_ byte: UInt8) -> Bool { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) }

private func lowercased(_ byte: UInt8) -> UInt8 {
    (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte | 0x20 : byte
}

private func hexValue(_ byte: UInt8) -> UInt8? {
    if isDigit(byte) { return byte - UInt8(ascii: "0") }
    let lower = byte | 0x20
    return lower >= UInt8(ascii: "a") && lower <= UInt8(ascii: "f") ? lower - UInt8(ascii: "a") + 10 : nil
}
