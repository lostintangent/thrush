import AppKit

/// The SF Symbol each action shows wherever it's offered: the menu bar, a tab's menu, New Tab's menu and the palette,
/// which reads the menu bar. One action never looks like two.
enum Symbol {
    static let newTab = "plus"
    static let newWindow = "macwindow.badge.plus"
    static let splitRight = "rectangle.split.2x1"
    static let splitDown = "rectangle.split.1x2"
    static let close = "xmark"
    static let closeWindow = "xmark.rectangle"
    static let reopen = "arrow.uturn.backward"
    static let clearRecents = "clock.badge.xmark"
    static let quitAndClose = "power"
    static let checkForUpdates = "arrow.down.circle"
    static let restartToUpdate = "arrow.clockwise.circle"
    static let whatsNew = "sparkles"
    static let secureKeyboardEntry = "lock.shield"
    static let zoomIn = "plus.magnifyingglass"
    static let zoomOut = "minus.magnifyingglass"
    static let actualSize = "1.magnifyingglass"
    static let selectOutput = "selection.pin.in.out"
    static let back = "chevron.left"
    static let forward = "chevron.right"
    static let reload = "arrow.clockwise"
    static let find = "magnifyingglass"
    static let findNext = "chevron.down"
    static let findPrevious = "chevron.up"
    static let palette = "command"
    static let quickTerminal = "menubar.dock.rectangle"
    static let theme = "swatchpalette"
    static let openLocation = "globe"
    static let previousTab = "rectangle.lefthalf.inset.filled.arrow.left"
    static let nextTab = "rectangle.righthalf.inset.filled.arrow.right"
    static let focusLeft = "arrow.left.square"
    static let focusRight = "arrow.right.square"
    static let focusUp = "arrow.up.square"
    static let focusDown = "arrow.down.square"
    static let moveDividerLeft = "arrow.left.to.line"
    static let moveDividerRight = "arrow.right.to.line"
    static let moveDividerUp = "arrow.up.to.line"
    static let moveDividerDown = "arrow.down.to.line"
    static let maximize = "arrow.up.left.and.arrow.down.right"
    static let restore = "arrow.down.right.and.arrow.up.left"
    static let pin = "pin"
    static let unpin = "pin.slash"
    static let tabColor = "paintpalette"
    static let renameTab = "pencil"
    static let favorite = "star"
    static let unfavorite = "star.slash"
    static let moveToNewWindow = "macwindow.on.rectangle"
    static let mergeAllWindows = "arrow.triangle.merge"
    static let folder = "folder"
    static let page = "globe"

    /// A favorite or recent location's icon: a folder, or a globe for a page.
    static func of(_ location: Location) -> String { location.isFolder ? folder : page }

    /// A symbol as a menu item's image, which follows the menu's appearance.
    static func image(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }
}
