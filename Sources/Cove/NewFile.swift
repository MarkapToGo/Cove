import AppKit
import UniformTypeIdentifiers

/// The kinds of empty files that can be made with a right-click.
enum NewFile: String, CaseIterable {
    case plain = "txt", markdown = "md", word = "docx", excel = "xlsx", powerPoint = "pptx"

    var ending: String { rawValue }

    var title: String {
        switch self {
        case .plain: text("Text File")
        case .markdown: text("Markdown File")
        case .word: text("Word Document")
        case .excel: text("Excel Spreadsheet")
        case .powerPoint: text("PowerPoint Presentation")
        }
    }

    /// Office files need some structure even when they are empty.
    var contents: Data {
        let folders = [Bundle.main.resourceURL, URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "Resources")]
        return folders.lazy.compactMap { $0.flatMap { try? Data(contentsOf: $0.appending(path: "Templates/blank.\(self.ending)")) } }.first ?? Data()
    }

    static func menu() -> NSMenu {
        let menu = NSMenu(title: text("New File"))
        for kind in allCases {
            let item = menu.addItem(withTitle: kind.title, action: #selector(BrowserWindowController.newFile(_:)), keyEquivalent: "")
            item.representedObject = kind.rawValue
            if Settings.shows(Settings.menuIcons), let type = UTType(filenameExtension: kind.ending) {
                item.image = NSWorkspace.shared.icon(for: type)
                item.image?.size = NSSize(width: 16, height: 16)
                item.keepImageVisible()
            }
            if kind == .markdown { menu.addItem(.separator()) }
        }
        return menu
    }

    /// The entry with all kinds below it.
    static func addMenu(to menu: NSMenu) {
        let item = menu.addItem(withTitle: text("New File"), action: nil, keyEquivalent: "")
        item.showIcon(for: "New File")
        item.submenu = self.menu()
    }
}
