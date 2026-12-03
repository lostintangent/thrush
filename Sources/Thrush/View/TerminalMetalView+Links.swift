import Foundation
import ThrushCore

extension Terminal.Link {
    /// The URL that Open Link opens, or `nil` for a link that only copies. ThrushCore decides where a link goes, and
    /// a web or app link opens as written.
    var openableURL: URL? {
        switch destination {
        case .web, .app: URL(string: uri)
        case .file, .inert: nil
        }
    }

    var copyTitle: String {
        if case .file = destination { return "Copy Path" }
        return "Copy Link"
    }
}

extension TerminalMetalView {
    /// Opens a web link through ``openURL`` and returns true. Other destinations return false, so the caller shows
    /// where the link goes first.
    func openWebLink(_ link: Terminal.Link) -> Bool {
        guard case .web = link.destination, let url = link.openableURL else { return false }
        openURL(url)
        return true
    }
}
