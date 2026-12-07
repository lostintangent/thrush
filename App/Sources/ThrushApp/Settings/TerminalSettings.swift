import AppKit
import SwiftUI
import Thrush

/// The settings every terminal draws and types with, saved in the app's defaults like any Mac app's. A launch argument
/// such as `-optionAsMeta left` sets one for a single run.
struct TerminalSettings: DynamicProperty {
    @AppStorage("fontFamily") var fontFamily = ""
    @AppStorage("fontSize") var fontSize = 13.0
    @AppStorage("optionAsMeta") var optionAsMeta = OptionAsMeta.off

    /// The sizes a terminal view draws, in points.
    static let sizes = 6.0...96.0

    /// The family to draw with, or `nil` for SF Mono, the system's monospaced font.
    var family: String? { fontFamily.isEmpty ? nil : fontFamily }

    /// The size in points, within the sizes a terminal draws whatever the defaults hold.
    var size: Double { fontSize.isFinite ? fontSize.clamped(to: Self.sizes) : 13 }

    /// The size a split shows, `offset` points from the chosen one.
    func size(offset: Double) -> Double { (size + offset).clamped(to: Self.sizes) }

    /// The offset that steps a split's size by `step` points from the size it shows.
    func offset(_ offset: Double, steppedBy step: Double) -> Double {
        (size(offset: offset) + step).clamped(to: Self.sizes) - size
    }

    /// The installed families whose fonts are monospaced and have Latin letters, which leaves out symbol fonts such as
    /// the app's own Nerd Font icons. SF Mono comes first in the picker as the system's font, so it isn't listed again.
    @MainActor static func monospacedFamilies() -> [String] {
        let manager = NSFontManager.shared
        let letters = CharacterSet(charactersIn: "a"..."z")
        return manager.availableFontFamilies.filter { family in
            guard family != "SF Mono", let regular = manager.availableMembers(ofFontFamily: family)?.first,
                  let name = regular.first as? String, let traits = (regular.last as? NSNumber)?.uintValue,
                  NSFontTraitMask(rawValue: traits).contains(.fixedPitchFontMask) else { return false }
            return NSFont(name: name, size: 13)?.coveredCharacterSet.isSuperset(of: letters) == true
        }
    }
}

extension TerminalView {
    /// A terminal drawn and typed as Settings say, `fontSizeOffset` points from the Settings size. Every terminal the
    /// app shows, in a split or the quick terminal, is made here, so they all look and type alike.
    init(_ client: TerminalClient, isActive: Bool = true, settings: TerminalSettings, fontSizeOffset: Double = 0) {
        self.init(client, isActive: isActive, fontFamily: settings.family,
                  fontSize: settings.size(offset: fontSizeOffset), optionAsMeta: settings.optionAsMeta.keys)
    }
}

/// The Option keys that are Meta, which the Settings window and the defaults name.
enum OptionAsMeta: String, CaseIterable {
    case off, left, right, both

    var name: String {
        switch self {
        case .off: "Off"
        case .left: "Left Option Key"
        case .right: "Right Option Key"
        case .both: "Both Option Keys"
        }
    }

    var keys: TerminalView.OptionKeys {
        switch self {
        case .off: []
        case .left: .left
        case .right: .right
        case .both: .both
        }
    }
}

extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double { min(max(self, range.lowerBound), range.upperBound) }
}
