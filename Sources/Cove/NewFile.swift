import AppKit
import UniformTypeIdentifiers

/// A kind of empty file that can be made with a right-click. Some are there from the start, others the user adds.
struct NewFile: Hashable, Identifiable {
    let ending: String
    var id: String { ending }

    static let plain = NewFile(ending: "txt"), markdown = NewFile(ending: "md"), word = NewFile(ending: "docx"), excel = NewFile(ending: "xlsx"), powerPoint = NewFile(ending: "pptx")
    static let standard = [plain, markdown, word, excel, powerPoint]

    var isOwn: Bool { !Self.standard.contains(self) }

    var title: String {
        switch self {
        case .plain: text("Text File")
        case .markdown: text("Markdown File")
        case .word: text("Word Document")
        case .excel: text("Excel Spreadsheet")
        case .powerPoint: text("PowerPoint Presentation")
        default: text("%@ File", ending.uppercased())
        }
    }

    var icon: NSImage { NSWorkspace.shared.icon(for: UTType(filenameExtension: ending) ?? .data) }

    /// Office files need some structure even when they are empty.
    var contents: Data {
        guard !isOwn else { return Data() }
        let folders = [Bundle.main.resourceURL, URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "Resources")]
        return folders.lazy.compactMap { $0.flatMap { try? Data(contentsOf: $0.appending(path: "Templates/blank.\(self.ending)")) } }.first ?? Data()
    }

    // MARK: What the user chose

    private static let allKey = "NewFileKinds", shownKey = "NewFileKindsShown"

    /// All kinds in the order of the menu, also those switched off.
    static var all: [NewFile] {
        get {
            let saved = (UserDefaults.standard.stringArray(forKey: allKey) ?? []).compactMap { own($0) }
            return saved + standard.filter { !saved.contains($0) }
        }
        set { UserDefaults.standard.set(newValue.map(\.ending), forKey: allKey) }
    }
    static var shown: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: shownKey) ?? [plain.ending, markdown.ending]) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: shownKey) }
    }

    /// What was typed as a kind, with or without the dot. Nil if it can't be the end of a file name.
    static func own(_ typed: String) -> NewFile? {
        let ending = typed.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "*.")).lowercased()
        guard (1...24).contains(ending.count), ending.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || "._-+".unicodeScalars.contains($0) }) else { return nil }
        return NewFile(ending: ending)
    }

    // MARK: Menu

    /// Built anew each time it opens, as the choice may have changed.
    private final class Builder: NSObject, NSMenuDelegate {
        static let shared = Builder()
        func menuNeedsUpdate(_ menu: NSMenu) { NewFile.fill(menu) }
    }

    static func fill(_ menu: NSMenu) {
        menu.removeAllItems()
        let shown = shown
        for kind in all where shown.contains(kind.ending) {
            let item = menu.addItem(withTitle: kind.title, action: #selector(BrowserWindowController.newFile(_:)), keyEquivalent: "")
            item.representedObject = kind.ending
            if Settings.shows(Settings.menuIcons) {
                item.image = kind.icon
                item.image?.size = NSSize(width: 16, height: 16)
                item.keepImageVisible()
            }
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: text("Choose File Types…"), action: #selector(AppDelegate.showSettings(_:)), keyEquivalent: "")
    }

    /// The entry with all kinds below it.
    static func addMenu(to menu: NSMenu) {
        let item = menu.addItem(withTitle: text("New File"), action: nil, keyEquivalent: "")
        item.showIcon(for: "New File")
        let kinds = NSMenu(title: text("New File"))
        fill(kinds)
        kinds.delegate = Builder.shared
        item.submenu = kinds
    }
}
