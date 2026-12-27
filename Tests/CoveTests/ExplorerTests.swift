import AppKit
import SwiftUI
import Testing
@testable import Cove
@testable import CoveCore

/// The Trash, the folder tree, the page with all drives, views that folders remember, and colors for code.
extension AppTests.PasteTests {
    private func snapshot(_ view: NSView?, _ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["COVE_PICTURES"], let view, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: name + ".png"))
    }

    private func cells(_ browser: BrowserWindowController) -> [PlaceCell] {
        func all(in view: NSView) -> [PlaceCell] { view.subviews.flatMap { ($0 as? PlaceCell).map { [$0] } ?? all(in: $0) } }
        browser.window?.layoutIfNeeded()
        return all(in: browser.sidebar.view)
    }

    private func outline(in view: NSView) -> KeyOutlineView? { view as? KeyOutlineView ?? view.subviews.lazy.compactMap { outline(in: $0) }.first }

    @Test func trashPageListsAndPutsBack() async throws {
        defer { cleanUp(); FileChanges.shared.answer = nil }
        let trash = trash, root = root
        controller.trash.model.folders = { [TrashFolder(folder: trash, disk: root)] }
        await FileChanges.shared.moveToTrash([root.appending(path: "Ziel/a.txt"), root.appending(path: "Ziel/b.txt")], window: nil)
        try Data("x".utf8).write(to: trash.appending(path: "fremd.txt"))
        let size = controller.window?.frame.size
        controller.showTrash(nil)
        let model = controller.trash.model
        try await wait { model.rows.count == 3 }
        #expect(controller.contentTrash != nil && controller.window?.title == Cove.text("Trash"))
        #expect(controller.sidebar.covering == .trash)
        #expect(model.rows.first { $0.name == "a.txt" }?.item.original == root.appending(path: "Ziel/a.txt"))
        #expect(model.rows.first { $0.name == "fremd.txt" }?.item.original == nil)
        try await Task.sleep(for: .milliseconds(300))
        snapshot(controller.window?.contentView?.superview, "trash")
        #expect(controller.window?.frame.size == size)
        // A closed Trash explains itself, without changing the window.
        chmod(trash.path, 0o300)
        await model.load()
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.isBlocked && model.rows.count == 2 && controller.window?.frame.size == size)
        snapshot(controller.window?.contentView?.superview, "trash-closed")
        chmod(trash.path, 0o700)
        await model.load()

        await model.putBack(model.rows.filter { $0.name == "a.txt" })
        #expect(text("Ziel/a.txt") == "alt")
        try await wait { model.rows.count == 2 }

        // The name is taken by now: "Skip" leaves both alone, "Keep Both" gives a new name.
        try Data("neuer".utf8).write(to: root.appending(path: "Ziel/b.txt"))
        FileChanges.shared.answer = { _ in .alertFirstButtonReturn }
        await model.putBack(model.rows.filter { $0.name == "b.txt" })
        #expect(text("Ziel/b.txt") == "neuer" && model.rows.count == 2)
        FileChanges.shared.answer = { _ in .alertSecondButtonReturn }
        await model.putBack(model.rows.filter { $0.name == "b.txt" })
        try await wait { model.rows.count == 1 }
        #expect(text("Ziel/b.txt") == "neuer" && text("Ziel/b 2.txt") == "alt")

        FileChanges.shared.undo(window: nil)
        try await wait { model.rows.count == 2 }
        #expect(text("Ziel/b 2.txt") == nil)
        controller.goBack(nil)
        #expect(controller.contentTrash == nil && controller.window?.title == "Ziel")
    }

    @Test func drivesPageShowsFreeSpace() async throws {
        defer { cleanUp() }
        controller.showDrives(nil)
        let model = controller.drives.model
        try await wait { !model.spaces.isEmpty }
        #expect(controller.window?.title == Cove.text("Drives"))
        #expect(model.drives.contains { $0.url.path == "/" } && model.drives.allSatisfy { $0.isDisk || $0.isCloudDrive })
        try await Task.sleep(for: .milliseconds(300))
        snapshot(controller.window?.contentView?.superview, "drives")
        let start = try #require(model.drives.first { $0.url.path == "/" })
        model.onOpen?(start)
        #expect(controller.contentDrives == nil && controller.folder.path == "/")

        // Both places can be hidden.
        let defaults = UserDefaults.standard
        defer { for key in [Settings.drives, Settings.trash] { defaults.removeObject(forKey: key) } }
        controller.window?.setContentSize(NSSize(width: 1000, height: 1400))
        func titles() -> [String] { cells(controller).compactMap { $0.textField?.stringValue } }
        try await wait { titles().contains(Cove.text("Trash")) && titles().contains(Cove.text("Drives")) }
        for key in [Settings.drives, Settings.trash] { defaults.set(false, forKey: key) }
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
        try await wait { !titles().contains(Cove.text("Trash")) && !titles().contains(Cove.text("Drives")) }
    }

    /// The folder behind it goes away, for example with its disk. The view stays, and the files are somewhere sensible afterwards.
    @Test func coversStayWhenTheirFolderGoes() async throws {
        defer { cleanUp() }
        let folder = root.appending(path: "Weg")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        controller.go(to: folder)
        try await wait { controller.list.root.url.lastPathComponent == "Weg" && controller.list.root.children != nil }
        try await Task.sleep(for: .milliseconds(500))
        controller.showDrives(nil)
        try FileManager.default.removeItem(at: folder)
        try await wait { controller.folder.lastPathComponent == root.lastPathComponent }
        #expect(controller.contentDrives != nil && controller.window?.title == Cove.text("Drives"))
        controller.goBack(nil)
        #expect(controller.contentDrives == nil && controller.window?.title == root.lastPathComponent)
        try await wait { controller.list.allItems.count == 3 }
    }

    @Test func treeUnfoldsInTheSidebar() async throws {
        let defaults = UserDefaults.standard, old = defaults.object(forKey: "Favorites")
        defer { cleanUp(); defaults.set(old, forKey: "Favorites"); defaults.removeObject(forKey: Settings.folderTree); NotificationCenter.default.post(name: .settingsChanged, object: nil) }
        let deep = root.appending(path: "Ziel/Innen/Tief", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        Settings.favorites = [root]
        controller.window?.setContentSize(NSSize(width: 1000, height: 1000))
        let tree = try #require(outline(in: controller.sidebar.view))
        func row(_ title: String) -> Int? { (0..<tree.numberOfRows).first { (tree.view(atColumn: 0, row: $0, makeIfNecessary: true) as? PlaceCell)?.textField?.stringValue == title } }
        let name = root.lastPathComponent
        try await wait { row(name) != nil }
        #expect(!tree.isExpandable(tree.item(atRow: row(name)!)), "nothing unfolds until the tree is switched on")
        let flat = tree.frameOfCell(atColumn: 0, row: row(name)!)

        controller.toggleFolderTree(nil)
        try await wait { controller.sidebar.isTree }
        tree.expandItem(tree.item(atRow: row(name)!))
        try await wait { row("Ziel") != nil && row("Quelle") != nil }
        #expect(row("a.txt") == nil, "only folders")
        #expect(tree.isRowSelected(row("Ziel")!), "the folder on screen is highlighted")
        tree.expandItem(tree.item(atRow: row("Ziel")!))
        try await wait { row("Innen") != nil }
        #expect(tree.frameOfCell(atColumn: 0, row: row("Innen")!).minX > tree.frameOfCell(atColumn: 0, row: row("Ziel")!).minX)
        controller.window?.displayIfNeeded()
        snapshot(controller.window?.contentView?.superview, "tree")

        // New folders appear, what is unfolded stays unfolded.
        try FileManager.default.createDirectory(at: root.appending(path: "Ziel/Neu"), withIntermediateDirectories: true)
        NotificationCenter.default.post(name: FileChanges.didFinish, object: nil)
        try await wait { row("Neu") != nil && row("Innen") != nil }

        controller.go(to: deep.deletingLastPathComponent())
        #expect(tree.isRowSelected(row("Innen")!))

        controller.toggleFolderTree(nil)
        try await wait { row("Ziel") == nil && row(name) != nil }
        #expect(tree.frameOfCell(atColumn: 0, row: row(name)!) == flat)
    }

    @Test func foldersRememberTheirView() async throws {
        let defaults = UserDefaults.standard, old = defaults.dictionary(forKey: FolderViews.changed)
        defer { cleanUp(); defaults.set(old, forKey: FolderViews.changed); defaults.removeObject(forKey: FolderViews.setting) }
        defaults.removeObject(forKey: FolderViews.changed)
        let inner = root.appending(path: "Ziel/Innen", directoryHint: .isDirectory), source = root.appending(path: "Quelle")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        let ziel = controller.folder
        controller.showAsIcons(nil)
        controller.largerIcons(nil)
        let size = controller.list.iconSide
        controller.go(to: source)
        #expect(controller.viewMode == .list, "other folders stay as they were")
        controller.list.adoptOrder(.size, ascending: false, sortingNow: true)
        controller.list.onSort?()
        controller.go(to: inner)
        #expect(controller.viewMode == .icons && controller.list.iconSide == size, "folders inside follow")
        #expect(controller.list.sorting.key == .name)
        controller.showAsColumns(nil)
        controller.go(to: ziel)
        #expect(controller.viewMode == .icons)
        controller.go(to: source)
        #expect(controller.viewMode == .list && controller.list.sorting.key == .size && !controller.list.sorting.isAscending)
        try await wait { controller.list.root.children?.count == 2 }

        // A new window finds the same.
        let second = BrowserWindowController(folder: inner)
        defer { second.close() }
        #expect(second.viewMode == .columns)
        // The home folder speaks only for itself.
        FolderViews.remember(.init(mode: .icons, iconSide: 64, key: .name, isAscending: true), for: .homeDirectory)
        #expect(FolderViews.look(of: .homeDirectory) != nil && FolderViews.look(of: .documentsDirectory) == nil)

        // Switched off, the view stays the same wherever you go.
        defaults.set(false, forKey: FolderViews.setting)
        controller.showAsList(nil)
        controller.go(to: ziel)
        #expect(controller.viewMode == .list)
        defaults.removeObject(forKey: FolderViews.standardMode)
    }

    @Test func codeHasColors() async throws {
        defer { cleanUp(); FileChanges.shared.answer = nil; UserDefaults.standard.removeObject(forKey: CodeInk.setting) }
        let url = root.appending(path: "Ziel/Beispiel.swift")
        let code = "import AppKit\n\n/// Says hello.\nstruct Greeting {\n    let name = \"Cove\", count = 42\n    func text() -> String { \"Hello \\(name)\" } // done\n}\n"
        try Data(code.utf8).write(to: url)
        #expect(await TextEditors.shared.show(url, beside: nil))
        let editor = try #require(TextEditors.shared.open.first { $0.url == url }), storage = try #require(editor.editor.textStorage)
        func color(_ word: String) -> NSColor? { storage.attribute(.foregroundColor, at: (storage.string as NSString).range(of: word).location, effectiveRange: nil) as? NSColor }
        try await wait { color("struct") == CodeInk.color(.keyword) }
        #expect(color("\"Cove\"") == CodeInk.color(.string) && color("42") == CodeInk.color(.number) && color("// done") == CodeInk.color(.comment))
        #expect(color("name") == .labelColor)
        #expect(!editor.hasChanges && editor.editor.undoManager?.canUndo != true, "colors are no change")
        snapshot(editor.window?.contentView, "code")

        editor.editor.insertText("var neu = 7\n", replacementRange: NSRange(location: 0, length: 0))
        try await wait { color("var") == CodeInk.color(.keyword) && color("7") == CodeInk.color(.number) }
        editor.editor.undoManager?.undo()
        #expect(editor.editor.string == code && !editor.hasChanges)

        UserDefaults.standard.set(false, forKey: CodeInk.setting)
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
        #expect(color("struct") == .labelColor)

        UserDefaults.standard.removeObject(forKey: CodeInk.setting)
        let shown = MarkdownText.render(MarkdownText.parse("```swift\nlet a = 1\nlet b = 2\n```"), from: url)
        let last = (shown.string as NSString).range(of: "let", options: .backwards).location
        #expect(shown.attribute(.foregroundColor, at: last, effectiveRange: nil) as? NSColor == CodeInk.color(.keyword))
        #expect(await TextEditors.shared.closeAll())
    }
}
