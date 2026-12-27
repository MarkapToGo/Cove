import AppKit
import Testing
@testable import Cove
@testable import CoveCore

/// Sizes and pictures in the list, right-click entries, search in subfolders, shelf, history and sidebar folders.
extension AppTests.PasteTests {
    private var list: FolderViewController { controller.panes[0].list }

    private func cell(_ name: String, _ column: String) -> NSTableCellView? {
        guard let row = (0..<list.outline.numberOfRows).first(where: { (list.outline.view(atColumn: 0, row: $0, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue == name })
        else { return nil }
        return list.outline.view(atColumn: list.outline.column(withIdentifier: .init(column)), row: row, makeIfNecessary: true) as? NSTableCellView
    }

    private func select(_ names: [String]) async throws {
        list.reveal(names.map { root.appending(path: $0) })
        try await wait { list.selectedItems.count == names.count }
    }

    @Test func folderSizesInTheList() async throws {
        defer { cleanUp() }
        list.mode = .list
        try Data(count: 5_000_000).write(to: root.appending(path: "Quelle/groß.bin"))
        controller.go(to: root)
        try await wait { list.allItems.count == 3 }
        try await wait { cell("Quelle", "size")?.textField?.stringValue.contains("5") == true }
        #expect(FolderSizes.shared.measured.first { $0.key.contains(root.lastPathComponent) && $0.key.hasSuffix("Quelle") }?.value == 5_000_006)
        // Sorted by size, the measured folder comes first.
        list.outline.sortDescriptors = [NSSortDescriptor(key: "size", ascending: false)]
        try await wait { list.allItems.first?.name == "Quelle" }
        list.outline.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
    }

    @Test func foldersMacOSAsksAboutAreNotMeasuredUnasked() {
        defer { cleanUp() }
        guard !Settings.hasFullDiskAccess else { return }
        #expect(!FolderSizes.shared.mayMeasure(.homeDirectory))
        #expect(!FolderSizes.shared.mayMeasure(.homeDirectory.appending(path: "Library/Mail")))
        #expect(!FolderSizes.shared.mayMeasure(URL(filePath: "/")))
        #expect(!FolderSizes.shared.mayMeasure(URL(filePath: "/Volumes/Platte")))
        #expect(FolderSizes.shared.mayMeasure(root))
    }

    @Test func picturesShowThemselvesInTheList() async throws {
        defer { cleanUp() }
        list.mode = .list
        let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 60, pixelsHigh: 60, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<60 { for y in 0..<60 { picture.setColor(.init(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: x, y: y) } }
        try picture.representation(using: .png, properties: [:])!.write(to: root.appending(path: "Ziel/rot.png"))
        func middle() -> NSColor? {
            guard let image = cell("rot.png", "name")?.imageView?.image, let data = image.tiffRepresentation, let map = NSBitmapImageRep(data: data) else { return nil }
            return map.colorAt(x: map.pixelsWide / 2, y: map.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)
        }
        try await wait { middle().map { $0.redComponent > 0.8 && $0.greenComponent < 0.35 && $0.blueComponent < 0.35 } == true }
    }

    @Test func searchInSubfolders() async throws {
        defer { cleanUp() }
        list.mode = .list
        controller.go(to: root)
        try await wait { list.allItems.count == 3 }
        list.filter = "a.txt"
        #expect(list.shownRoot.isEmpty)
        list.searchesSubfolders = true
        try await wait { list.shownRoot.count == 2 && !list.isSearching }
        #expect(Set(["Quelle", "Ziel"]) == Set((0..<2).compactMap { (list.outline.view(atColumn: list.outline.column(withIdentifier: .init("where")), row: $0, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue }))
        // A found file that goes away leaves the results.
        try await select(["Quelle/a.txt"])
        await FileChanges.shared.moveToTrash(list.selectedItems.map(\.url), window: nil)
        try await wait { list.shownRoot.count == 1 && !list.isSearching }
        // Going elsewhere ends the search.
        controller.go(to: root.appending(path: "Ziel"))
        try await wait { list.searchResults == nil && list.allItems.count == 2 && list.shownRoot.count == 2 }
        #expect(list.searchBar.isHidden)
    }

    /// Such as Downloads that were moved to another disk.
    @Test func searchInALinkedFolder() async throws {
        defer { cleanUp() }
        let link = root.appending(path: "Link", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appending(path: "Quelle"))
        try FileManager.default.createDirectory(at: root.appending(path: "Quelle/Innen"), withIntermediateDirectories: false)
        try Data().write(to: root.appending(path: "Quelle/Innen/tief.txt"))
        list.mode = .list
        controller.go(to: link)
        try await wait { list.allItems.count == 3 }
        list.filter = ".txt"
        list.searchesSubfolders = true
        try await wait { !list.isSearching }
        #expect(Set(list.shownRoot.map(\.url.lastPathComponent)) == ["a.txt", "b.txt", "tief.txt"])
        #expect(Set((0..<3).compactMap { (list.outline.view(atColumn: list.outline.column(withIdentifier: .init("where")), row: $0, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue }) == ["This Folder", "Innen"])
        // Named as in the list.
        let found = Set(list.shownRoot.map(\.url.path))
        list.endSearch()
        #expect(list.shownRoot.count == 3 && list.shownRoot.count { found.contains($0.url.path) } == 2)
        // Apple's own apps lie somewhere else, but are shown and found beside the others.
        controller.go(to: URL(filePath: "/Applications", directoryHint: .isDirectory))
        list.filter = "terminal.app"
        try await wait { !list.isSearching && list.shownRoot.contains { $0.url.path == "/System/Applications/Utilities/Terminal.app" } }
        let row = try #require(list.shownRoot.firstIndex { $0.url.lastPathComponent == "Terminal.app" })
        #expect((list.outline.view(atColumn: list.outline.column(withIdentifier: .init("where")), row: row, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue == "Utilities")
    }

    /// Typed before a slow folder is there, the search still goes further down.
    @Test func searchBeforeTheFolderIsRead() async throws {
        defer { cleanUp() }
        list.mode = .list
        controller.go(to: root)
        list.filter = ""
        #expect(list.root.children == nil)
        list.searchesSubfolders = true
        list.filter = "a.txt"
        #expect(list.root.children == nil && list.isSearching)
        try await wait { list.shownRoot.count == 2 && !list.isSearching && list.root.children != nil }
        list.endSearch()
        // Only names: nothing is claimed about a folder that isn't there yet.
        list.searchesSubfolders = false
        controller.go(to: root.appending(path: "Ziel"))
        list.filter = "b"
        #expect(list.root.children == nil && list.shownRoot.isEmpty)
        try await wait { list.shownRoot.map(\.url.lastPathComponent) == ["b.txt"] }
        list.endSearch()
        #expect(list.shownRoot.count == 2)
    }

    /// What was unfolded among the results stays up to date, and sorting doesn't search again.
    @Test func resultsStayUpToDateAndAreSortedInPlace() async throws {
        defer { cleanUp() }
        list.mode = .list
        let deep = root.appending(path: "Quelle/tief/Fund eins"), other = root.appending(path: "Quelle/tief/Fund zwei")
        for folder in [deep, other] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data(count: 10).write(to: deep.appending(path: "x.txt")); try Data(count: 20).write(to: deep.appending(path: "y.txt")); try Data(count: 3_000_000).write(to: other.appending(path: "z.bin"))
        controller.go(to: root)
        try await wait { list.allItems.count == 3 }
        list.searchesSubfolders = true
        list.filter = "Fund"
        try await wait { list.shownRoot.count == 2 && !list.isSearching }
        let node = try #require(list.shownRoot.first { $0.url.lastPathComponent == "Fund eins" })
        list.outline.expandItem(node)
        try await wait { node.children?.count == 2 }
        await FileChanges.shared.moveToTrash([deep.appending(path: "x.txt")], window: nil)
        try await wait { node.children?.count == 1 && !list.isSearching }
        #expect(list.shownRoot.contains { $0 === node } && list.outline.isItemExpanded(node), "stays unfolded with its new date")

        list.outline.sortDescriptors = [NSSortDescriptor(key: "size", ascending: false)]
        #expect(!list.isSearching, "only sorted")
        try await wait { list.shownRoot.map(\.url.lastPathComponent) == ["Fund zwei", "Fund eins"] }
        #expect(!list.isSearching)
        list.outline.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        #expect(list.shownRoot.map(\.url.lastPathComponent) == ["Fund eins", "Fund zwei"] && list.outline.isItemExpanded(node))
        list.endSearch()
    }

    @Test func rightClickEntries() async throws {
        defer { cleanUp() }
        try await wait { list.allItems.count == 2 }
        try await select(["Ziel/a.txt", "Ziel/b.txt"])
        list.copyPath(nil)
        let copied = NSPasteboard.forFiles.string(forType: .string)?.split(separator: "\n").map(String.init) ?? []
        #expect(Set(copied) == Set(["a.txt", "b.txt"].map { root.appending(path: "Ziel/\($0)").path }))
        list.putOnShelf(nil)
        #expect(Set(Shelf.shared.files.map(\.lastPathComponent)) == ["a.txt", "b.txt"])
        Shelf.shared.clear()

        // The menu itself, for a file, for a folder and for the empty space.
        list.mode = .icons
        defer { list.mode = .list }
        try await wait { list.icons.menu != nil }
        let menu = NSMenu()
        func titles() -> [String] { list.menuNeedsUpdate(menu); return menu.items.map(\.title) }
        let openWith = Cove.text("Open With"), terminal = Cove.text("Open in Terminal"), path = Cove.text("Copy Path")
        list.icons.clickedIndex = 0
        #expect(titles().contains(openWith) && titles().contains(terminal) && titles().contains(path))
        let apps = try #require(menu.item(withTitle: openWith)?.submenu)
        #expect(apps.items.contains { $0.title.contains("TextEdit") }, "TextEdit opens text files")
        #expect(apps.items.last?.title == Cove.text("Other…"))
        // Every entry has its little picture, unless the setting is off.
        #expect(menu.items.allSatisfy { $0.isSeparatorItem || $0.view is TagRow || $0.image != nil })
        UserDefaults.standard.set(false, forKey: Settings.menuIcons)
        _ = titles()
        if #available(macOS 27.0, *) { #expect(menu.items.allSatisfy { $0.isSeparatorItem || $0.view is TagRow || $0.preferredImageVisibility == .hidden }) }
        UserDefaults.standard.removeObject(forKey: Settings.menuIcons)
        list.icons.clickedIndex = nil
        #expect(!titles().contains(openWith) && titles().contains(terminal) && titles().contains(path))
        controller.go(to: root)
        try await wait { list.allItems.count == 3 }
        list.icons.clickedIndex = 0
        #expect(!titles().contains(openWith), "folders open in Cove")
    }

    @Test func shelfCollectsAndLetsGo() async throws {
        defer { cleanUp(); Shelf.shared.clear() }
        try Data("eins".utf8).write(to: root.appending(path: "Quelle/eins.txt"))
        try Data("zwei".utf8).write(to: root.appending(path: "zwei.txt"))
        let files = [root.appending(path: "Quelle/eins.txt"), root.appending(path: "zwei.txt")]
        Shelf.shared.add([files[0]])
        Shelf.shared.add(files)
        #expect(Shelf.shared.files == files, "nothing twice")
        _ = await FileChanges.shared.transfer(files, to: root.appending(path: "Ziel"), move: true, window: controller.window)
        #expect(text("Ziel/eins.txt") == "eins" && text("Ziel/zwei.txt") == "zwei")
        try await wait { Shelf.shared.files.isEmpty }
    }

    @Test func historyUndoesSingleSteps() async throws {
        defer { cleanUp(); FileChanges.shared.clearHistory() }
        let changes = FileChanges.shared, folder = root.appending(path: "Ziel")
        changes.clearHistory()
        _ = await changes.rename(folder.appending(path: "a.txt"), to: "x.txt", window: nil)
        _ = await changes.rename(folder.appending(path: "b.txt"), to: "y.txt", window: nil)
        #expect(changes.history.map(\.detail) == ["a.txt → x.txt", "b.txt → y.txt"])
        // The older one first. The newer one stays.
        changes.toggle(changes.history[0], window: nil)
        try await wait { idle() && changes.history[0].isUndone }
        #expect(try names() == ["a.txt", "y.txt"])
        #expect(!changes.history[1].isUndone)
        changes.toggle(changes.history[0], window: nil)
        try await wait { idle() && !changes.history[0].isUndone }
        #expect(try names() == ["x.txt", "y.txt"])
        // Switched off, it keeps nothing, and undo still works.
        UserDefaults.standard.set(false, forKey: Settings.history)
        defer { UserDefaults.standard.removeObject(forKey: Settings.history) }
        changes.clearHistory()
        _ = await changes.rename(folder.appending(path: "x.txt"), to: "z.txt", window: nil)
        #expect(changes.history.isEmpty)
        changes.undo(window: nil)
        try await wait { idle() && (try? names()) == ["x.txt", "y.txt"] }
    }

    @Test func ejectingAsksFirst() async throws {
        defer { cleanUp() }
        // Only the question and its Cancel button. Really ejecting is tested with a disk image.
        controller.sidebar.eject(.init(title: "Platte", url: root, symbol: "externaldrive", canEject: true))
        try await wait { controller.window?.attachedSheet != nil }
        #expect(FileManager.default.fileExists(atPath: root.path))
        try await answer(Cove.text("Cancel"))
        try await Task.sleep(for: .milliseconds(200))
        #expect(controller.window?.attachedSheet == nil, "no error, because nothing was ejected")
    }

    @Test func shelfIsAnIconThatOpensForFiles() async throws {
        defer { cleanUp(); Shelf.shared.clear() }
        Shelf.shared.clear()
        let sidebar = controller.sidebar.view, tray = try #require(controller.sidebar.shelf.view as? ShelfTray)
        func height() -> CGFloat { sidebar.layoutSubtreeIfNeeded(); return tray.frame.height }
        #expect(height() == ShelfTray.low && tray.frame.minY == 0 && tray.label.isHidden)
        // Files held over it open the field. Moving away closes it.
        let drag = FakeDrag([root.appending(path: "Ziel/a.txt")], [.copy, .move, .generic])
        #expect(tray.draggingEntered(drag) == .generic)
        #expect(height() == ShelfTray.high && tray.frame.minY == 0 && !tray.label.isHidden)
        tray.draggingExited(drag)
        #expect(height() == ShelfTray.low && tray.label.isHidden && Shelf.shared.files.isEmpty)
        // Dropping puts them on the shelf and leaves them where they are.
        _ = tray.draggingEntered(drag)
        #expect(tray.performDragOperation(drag))
        tray.draggingEnded(drag)
        #expect(height() == ShelfTray.low && tray.count == 1)
        #expect(text("Ziel/a.txt") == "alt")

        // A click lists the files, and the button copies them into the folder on screen.
        controller.go(to: root)
        try await wait { list.allItems.count == 3 }
        #expect(tray.accessibilityPerformPress())
        let popover = controller.sidebar.shelf.popover
        #expect(popover.isShown)
        let content = try #require(popover.contentViewController?.view)
        content.layoutSubtreeIfNeeded()
        func buttons(in view: NSView) -> [NSButton] { view.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? buttons(in: $0) } }
        // Name and buttons are really visible, not squeezed to nothing.
        func fields(in view: NSView) -> [NSTextField] { view.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? fields(in: $0) } }
        let name = try #require(fields(in: content).first { $0.stringValue == "a.txt" })
        for part in [name] + buttons(in: content) as [NSView] {
            let frame = part.convert(part.bounds, to: content)
            #expect(frame.width > 25 && frame.height > 10 && content.bounds.contains(frame), "\(part) \(frame)")
        }
        try #require(buttons(in: content).first { $0.title == Cove.text("Copy Here") }).performClick(nil)
        try await wait { text("a.txt") == "alt" && idle() }
        try await wait { !popover.isShown }
    }

    @Test func ownFoldersInTheSidebar() async throws {
        let before = UserDefaults.standard.object(forKey: "Favorites")
        defer { UserDefaults.standard.set(before, forKey: "Favorites"); cleanUp() }
        let sidebar = SidebarViewController()
        sidebar.loadViewIfNeeded()
        Settings.favorites = [root, root, root.appending(path: "Quelle")]
        #expect(Settings.favorites.count == 2, "nothing twice")
        try await wait { sidebar.places.filter { $0.1.path.hasPrefix(root.path) }.count == 2 }
        Settings.favorites = []
        try await wait { !sidebar.places.contains { $0.1.path.hasPrefix(root.path) } }
    }
}
