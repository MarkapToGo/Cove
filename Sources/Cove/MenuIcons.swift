import AppKit

extension NSMenuItem {
    /// Small pictures in front of the entries of a right-click menu, by their English text.
    private static let symbols = [
        "Open": "arrow.up.forward.square", "Open With": "square.grid.2x2", "Open in New Tab": "plus.square.on.square", "Open Side by Side": "rectangle.split.2x1",
        "Open in Other Pane": "rectangle.split.2x1", "Quick Look": "eye", "Show in Finder": "macwindow", "Open in Terminal": "apple.terminal",
        "Copy": "doc.on.doc", "Copy Path": "link", "Put on Shelf": "tray.and.arrow.down", "Compare": "arrow.left.arrow.right", "Duplicate": "plus.rectangle.on.rectangle", "Rename": "pencil",
        "Copy to Other Pane": "arrow.right.doc.on.clipboard", "Move to Other Pane": "arrow.right.square", "Move to Trash": "trash", "Delete Permanently…": "trash.slash", "Drive Icon": "externaldrive", "New File": "doc.badge.plus", "Cut": "scissors", "Restore Default Favorites": "arrow.counterclockwise",
        "New Folder": "folder.badge.plus", "Paste": "doc.on.clipboard", "Eject": "eject", "Remove from Sidebar": "minus.circle", "Remove from This List": "minus.circle", "Hide in Sidebar": "eye.slash",
        "Add to Favorites": "star", "Move Up": "arrow.up", "Move Down": "arrow.down", "Look Inside": "doc.text.magnifyingglass",
        "Connect": "bolt.horizontal", "Disconnect": "eject", "Connect Cloud Storage…": "cloud", "Connect to Server…": "network", "Add Folder…": "folder.badge.plus",
        "Edit in Cove": "square.and.pencil", "Compress": "archivebox", "Unpack": "shippingbox", "Get Info": "info.circle",
        "Save a Copy…": "square.and.arrow.down",
    ]

    func showIcon(for title: String) {
        guard Settings.shows(Settings.menuIcons), let symbol = Self.symbols[title] else {
            // macOS adds pictures of its own to entries it knows, such as "Copy".
            image = nil
            if #available(macOS 27.0, *) { preferredImageVisibility = .hidden }
            return
        }
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        keepImageVisible()
    }

    /// Since macOS 27, menus leave out pictures unless told otherwise.
    func keepImageVisible() { if #available(macOS 27.0, *) { preferredImageVisibility = .visible } }
}
