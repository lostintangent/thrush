// Where a link goes, decided from its URI alone, since its text can say anything. A web link opens at once, so the
// core takes one only in a form every URL parser reads alike: `http` or `https`, then `//`, a plain host and an
// optional port. Any other web URI only copies, which leaves out the forms that disguise where a link goes, such as a
// user before `@`, an escape or a Unicode name. Any other link shows where it goes before it opens, so the core reads
// no host for it.
//
// Everything here works on the URI's bytes, because comparing strings would link Unicode's tables.

extension Terminal.Link {
    package enum Destination: Equatable {
        /// An `http` or `https` page with a plain host, which a click or tap opens.
        case web
        /// Any other scheme, such as `mailto`, `ssh` or an app's own. It can launch an app, so a click or tap
        /// shows where it goes first.
        case app
        /// A path on the machine the program ran on, which is often not this device. The system would resolve
        /// the path here whatever the host, so Thrush offers it to copy and never opens it.
        case file(path: String)
        /// A URI that Thrush only copies: one with a control, a direction mark or a backslash, which can hide where
        /// it goes, a web URI in any other form, a `javascript` or `data` URI, or one without a scheme.
        case inert

        package static func == (a: Self, b: Self) -> Bool {
            switch (a, b) {
            case (.web, .web), (.app, .app), (.inert, .inert): true
            case (.file(let a), .file(let b)): a.utf8.elementsEqual(b.utf8)
            default: false
            }
        }
    }

    package var destination: Destination {
        let bytes = Array(uri.utf8)
        guard !uri.unicodeScalars.contains(where: { isControlOrDirectionMark($0) || $0 == "\\" }),
              let colon = bytes.firstIndex(of: UInt8(ascii: ":")), colon > 0, isLetter(bytes[0]),
              bytes[..<colon].allSatisfy({ isLetter($0) || isDigit($0) || "+-.".utf8.contains($0) }) else {
            return .inert
        }
        // Setting the 0x20 bit lowercases a letter and leaves a digit, `+`, `-` or `.` as it is.
        let scheme = bytes[..<colon].map { $0 | 0x20 }, rest = bytes[(colon + 1)...]
        func isScheme(_ name: String) -> Bool { scheme.elementsEqual(name.utf8) }
        if isScheme("http") || isScheme("https") { return isPlainAuthority(rest) ? .web : .inert }
        if isScheme("file") { return filePath(rest).map { .file(path: $0) } ?? .inert }
        return isScheme("javascript") || isScheme("data") ? .inert : .app
    }

    /// The URI of a web page on the computer the program runs on, such as a dev server's `http://localhost:5173/`,
    /// or `nil` for any other link. Its host is `localhost`, a name that ends in `.localhost`, a `127` address or
    /// `[::1]`. A server that listens on every address names its host `0.0.0.0` or `[::]`, which a browser can't
    /// open, so either reads as `localhost`.
    package var localAddress: String? {
        guard case .web = destination else { return nil }
        let bytes = Array(uri.utf8)
        let start = bytes.firstIndex(of: UInt8(ascii: ":"))! + 3
        let end = bytes[start...].firstIndex { "/?#".utf8.contains($0) } ?? bytes.endIndex
        var hostEnd = end
        if let colon = bytes[start..<end].lastIndex(of: UInt8(ascii: ":")),
           !bytes[colon..<end].contains(UInt8(ascii: "]")) {
            hostEnd = colon
        }
        let host = bytes[start..<hostEnd].map { isLetter($0) ? $0 | 0x20 : $0 }
        func isHost(_ name: String) -> Bool { host.elementsEqual(name.utf8) }
        if isHost("0.0.0.0") || isHost("[::]") {
            return String(decoding: bytes[..<start] + Array("localhost".utf8) + bytes[hostEnd...], as: UTF8.self)
        }
        // A web host whose last label starts with a digit is a dotted quad, while a name such as `127.example.` may
        // end in a dot.
        let isLoopback = host.starts(with: "127.".utf8)
            && host.split(separator: UInt8(ascii: ".")).last?.first.map(isDigit) == true
        let isLocal = isHost("localhost") || host.reversed().starts(with: ".localhost".utf8.reversed())
            || isLoopback || isHost("[::1]")
        return isLocal ? uri : nil
    }

    /// What Copy Link puts on the pasteboard, or for a file link, what Copy Path does.
    package var copiedText: String {
        if case .file(let path) = destination { return path }
        return uri
    }

    /// Where the link goes as menus, alerts, tooltips and VoiceOver show it: the URI as written, or a file link's path,
    /// which it only copies. Anything in the URI outside visible ASCII, spaces included, shows as percent escapes, so a
    /// lookalike letter, a control or a direction mark can't disguise where it goes. A long one keeps its start and end.
    package var displayedDestination: String {
        var shown: [Unicode.Scalar] = []
        if case .file(let path) = destination {
            shown = Array(path.unicodeScalars)
        } else {
            let digits = Array("0123456789ABCDEF".unicodeScalars)
            for byte in uri.utf8 {
                if (0x21...0x7E).contains(byte) {
                    shown.append(Unicode.Scalar(byte))
                } else {
                    shown += ["%", digits[Int(byte >> 4)], digits[Int(byte & 15)]]
                }
            }
        }
        if shown.count > 160 { shown.replaceSubrange(106..<shown.count - 53, with: ["…"]) }
        var text = ""
        text.unicodeScalars.append(contentsOf: shown)
        return text
    }
}

/// Whether what follows a web URI's scheme is `//`, a plain host and an optional port, before any path, query or
/// fragment. A plain host is a name of ASCII letters, digits, hyphens, underscores and dots, where only the last label
/// may be empty, as in `example.com.`, or hex digits and colons in brackets, as an IPv6 address. A browser reads a name
/// whose last label is a number as an IPv4 address, so a name whose last label starts with a digit must be the dotted
/// quad a browser would write.
private func isPlainAuthority(_ rest: ArraySlice<UInt8>) -> Bool {
    guard rest.starts(with: "//".utf8) else { return false }
    let authority = rest.dropFirst(2).prefix { !"/?#".utf8.contains($0) }
    var host = authority
    if let colon = authority.lastIndex(of: UInt8(ascii: ":")), !authority[colon...].contains(UInt8(ascii: "]")) {
        guard let port = number(authority[(colon + 1)...], digits: 5), port <= 65_535 else { return false }
        host = authority[..<colon]
    }
    if host.first == UInt8(ascii: "[") {
        let address = host.dropFirst().dropLast()
        return host.last == UInt8(ascii: "]") && address.contains(UInt8(ascii: ":"))
            && address.allSatisfy { hexValue($0) != nil || $0 == UInt8(ascii: ":") }
    }
    var labels = host.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
    if labels.count > 1, labels.last!.isEmpty { labels.removeLast() }
    let isNameByte = { (byte: UInt8) in isLetter(byte) || isDigit(byte) || "-_".utf8.contains(byte) }
    guard labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy(isNameByte) }) else { return false }
    guard isDigit(labels.last!.first!) else { return true }
    let parts = host.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
    return parts.count == 4 && parts.allSatisfy { part in
        (part.count == 1 || part.first != UInt8(ascii: "0")) && (number(part, digits: 3) ?? 256) <= 255
    }
}

/// The value of one to `digits` decimal digits, or `nil` for anything else.
private func number(_ text: ArraySlice<UInt8>, digits: Int) -> Int? {
    guard (1...digits).contains(text.count), text.allSatisfy(isDigit) else { return nil }
    return text.reduce(0) { $0 * 10 + Int($1 - UInt8(ascii: "0")) }
}

/// A file URI's path with its escapes decoded, or `nil` when it's empty, isn't UTF-8 or holds a control, which
/// pasting it into a shell could run as a command, or a direction mark, which could disguise it.
private func filePath(_ rest: ArraySlice<UInt8>) -> String? {
    var text = rest
    if text.starts(with: "//".utf8) { text = text.dropFirst(2).drop { !"/?#".utf8.contains($0) } }
    text = text.prefix { $0 != UInt8(ascii: "?") && $0 != UInt8(ascii: "#") }
    var bytes: [UInt8] = []
    while let byte = text.popFirst() {
        if byte == UInt8(ascii: "%"), let high = text.first.flatMap(hexValue),
           let low = text.dropFirst().first.flatMap(hexValue) {
            bytes.append(high << 4 | low)
            text = text.dropFirst(2)
        } else {
            bytes.append(byte)
        }
    }
    let path = String(decoding: bytes, as: UTF8.self)
    let plain = !bytes.isEmpty && path.utf8.elementsEqual(bytes)
    return plain && !path.unicodeScalars.contains(where: isControlOrDirectionMark) ? path : nil
}

/// A control, or a character that sets the direction of the text around it, which can make a URI read in another
/// order than it goes.
private func isControlOrDirectionMark(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0..<0x20, 0x7F...0x9F, 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: true
    default: false
    }
}

private func isLetter(_ byte: UInt8) -> Bool { (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte | 0x20) }

private func isDigit(_ byte: UInt8) -> Bool { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) }

private func hexValue(_ byte: UInt8) -> UInt8? {
    if isDigit(byte) { return byte - UInt8(ascii: "0") }
    let lower = byte | 0x20
    return lower >= UInt8(ascii: "a") && lower <= UInt8(ascii: "f") ? lower - UInt8(ascii: "a") + 10 : nil
}
