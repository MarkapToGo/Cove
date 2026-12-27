import AppKit
import Testing
@testable import Cove
@testable import CoveCore

/// Searching inside files, by kind, date and size, and searches kept in the sidebar.
extension AppTests.PasteTests {
    private var list: FolderViewController { controller.list }

    private func snapshot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["COVE_PICTURES"], let view = controller.window?.contentView?.superview, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        controller.window?.layoutIfNeeded()
        view.cacheDisplay(in: view.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: name + ".png"))
    }

    private func outline(in view: NSView) -> NSOutlineView? { (view as? NSOutlineView) ?? view.subviews.lazy.compactMap { self.outline(in: $0) }.first }

    /// The rows of the sidebar.
    private var rows: [String] {
        guard let tree = outline(in: controller.sidebar.view) else { return [] }
        return (0..<tree.numberOfRows).map { (tree.view(atColumn: 0, row: $0, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue ?? "" }
    }

    @Test func searchesInsideFiles() async throws {
        defer {
            cleanUp()
            for key in [Settings.searchesInside, "Searches"] { UserDefaults.standard.removeObject(forKey: key) }
            for editor in TextEditors.shared.open { editor.close() }
        }
        try FileManager.default.createDirectory(at: root.appending(path: "Quelle/config"), withIntermediateDirectories: true)
        try Data("motd=Hallo\n# Schutz\nspawn-protection=16\nx=1\nSpawn-Protection-Extra=2\n".utf8).write(to: root.appending(path: "Quelle/config/server.properties"))
        try Data("[a]\nspawn-protection = 3\n".utf8).write(to: root.appending(path: "Ziel/mod.toml"))
        try Data(count: 2_000_000).write(to: root.appending(path: "Ziel/leer.bin"))
        list.mode = .list
        controller.go(to: root)
        try await wait { list.allItems.count == 3 }
        #expect(list.searchBar.isHidden)

        list.filter = "spawn-protection"
        #expect(!list.searchBar.isHidden && list.shownRoot.isEmpty)
        list.searchesSubfolders = true
        try await wait { !list.isSearching }
        #expect(list.shownRoot.isEmpty, "only names so far")
        list.searchBar.inside.performClick(nil)
        try await wait { list.shownRoot.count == 2 && !list.isSearching }
        #expect(UserDefaults.standard.bool(forKey: Settings.searchesInside))
        func column(_ id: String) -> NSTableColumn? { list.outline.tableColumn(withIdentifier: .init(id)) }
        #expect(column("found")?.isHidden == false && column("where")?.isHidden == false && column("kind")?.isHidden == true && column("size")?.isHidden == true)
        let row = try #require(list.shownRoot.firstIndex { $0.url.lastPathComponent == "server.properties" })
        let cell = list.outline.view(atColumn: list.outline.column(withIdentifier: .init("found")), row: row, makeIfNecessary: true) as? NSTableCellView
        #expect(cell?.textField?.stringValue == Cove.text("Line %@", "3") + ": spawn-protection=16  +1" && cell?.toolTip == "3: spawn-protection=16\n5: Spawn-Protection-Extra=2")
        snapshot("search-inside")

        // Opening it goes to the line.
        list.open([list.shownRoot[row]], inTabs: false)
        try await wait { TextEditors.shared.open.contains { $0.url.lastPathComponent == "server.properties" } }
        let editor = try #require(TextEditors.shared.open.first { $0.url.lastPathComponent == "server.properties" })
        try await wait { (editor.editor.string as NSString).substring(with: editor.editor.selectedRange()) == "spawn-protection" }
        #expect(editor.window?.subtitle.contains("3") == true)

        // Kind and size narrow it down, also without words.
        list.rules = SearchRules(kind: .text)
        try await wait { list.shownRoot.count == 2 && !list.isSearching }
        list.filter = ""
        #expect(list.isFiltering && !list.searchBar.isHidden)
        try await wait { !list.isSearching && list.shownRoot.count >= 3 }
        list.searchBar.kind.selectItem(at: 0)
        list.searchBar.size.selectItem(at: 2)
        _ = list.searchBar.size.target?.perform(list.searchBar.size.action, with: nil)
        #expect(list.rules == SearchRules(size: .small) && list.searchBar.size.layer!.borderWidth > 0 && list.searchBar.kind.layer?.borderWidth == 0, "what is chosen stands out")
        try await wait { !list.isSearching && !list.shownRoot.contains { $0.url.lastPathComponent == "leer.bin" } && !list.shownRoot.isEmpty }
        #expect(!list.shownRoot.contains { $0.item?.isFolder == true } && column("found")?.isHidden == true && column("size")?.isHidden == false)
        snapshot("search-rules")

        // The cross ends everything.
        list.searchBar.close.performClick(nil)
        #expect(list.searchBar.isHidden && list.rules.isEmpty && list.shownRoot.count == 3 && column("kind")?.isHidden == false && column("where")?.isHidden == true)
    }

    /// What is found while a name is being typed shows up afterwards.
    @Test func resultsWaitForRenaming() async throws {
        defer { cleanUp() }
        for folder in 0..<40 {
            let url = root.appending(path: "Viel/\(folder)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            for file in 0..<300 { FileManager.default.createFile(atPath: url.appending(path: file % 30 == 0 ? "treffer \(file).txt" : "x\(file)").path, contents: nil) }
        }
        list.mode = .list
        controller.go(to: root.appending(path: "Viel"))
        try await wait { list.allItems.count == 40 }
        list.searchesSubfolders = true
        list.filter = "treffer"
        for _ in 0..<5000 where list.shownRoot.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        list.outline.selectRowIndexes([0], byExtendingSelection: false)
        list.renameSelection(nil)
        try await wait { !list.isSearching }
        try #require(controller.window?.firstResponder as? NSTextView).doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try await wait { list.shownRoot.count == 400 && !list.isSearching }
    }

    @Test func searchesCanBeKept() async throws {
        defer { cleanUp(); UserDefaults.standard.removeObject(forKey: "Searches"); UserDefaults.standard.removeObject(forKey: Settings.searchesInside) }
        list.mode = .list
        controller.go(to: root)
        try await wait { list.allItems.count == 3 && !rows.isEmpty }
        #expect(!rows.contains(Cove.text("Searches")))
        let search = SavedSearch(id: "eins", name: "Alles mit a", folder: root.path, words: "a.txt", isDeep: true, isInside: false, rules: .init(kind: .text))
        Settings.searches = [search, SavedSearch(id: "zwei", name: "Fehlt", folder: "/gibt/es/nicht", words: "x", isDeep: false, isInside: false, rules: .init())]
        try await wait { rows.contains("Alles mit a") && rows.contains(Cove.text("Searches")) }

        controller.go(to: root.appending(path: "Ziel"))
        try await wait { list.root.url.lastPathComponent == "Ziel" }
        controller.look(for: search)
        try await wait { list.shownRoot.count == 2 && !list.isSearching }
        #expect(controller.folder.standardizedFileURL.path == root.standardizedFileURL.path && list.filter == "a.txt" && list.rules.kind == .text && controller.sidebar.search == "eins")
        let tree = try #require(outline(in: controller.sidebar.view))
        try await wait { tree.selectedRow >= 0 && rows[tree.selectedRow] == "Alles mit a" }
        snapshot("search-kept")
        // Another word, and it is no longer that search.
        list.filter = "b"
        #expect(controller.sidebar.search == nil)
        list.filter = "a.txt"
        #expect(controller.sidebar.search == "eins")

        let menu = NSMenu()
        controller.sidebar.fill(menu, row: try #require(rows.firstIndex(of: "Alles mit a")))
        #expect(menu.items.map(\.title) == ["Rename…", "Move Down", "Remove from Sidebar"].map { Cove.text($0) })
        menu.performActionForItem(at: 1)
        #expect(Settings.searches.map(\.id) == ["zwei", "eins"])
        try await wait { (rows.firstIndex(of: "Fehlt") ?? 99) < (rows.firstIndex(of: "Alles mit a") ?? 0) }
        controller.sidebar.fill(menu, row: try #require(rows.firstIndex(of: "Fehlt")))
        menu.performActionForItem(at: menu.items.count - 1)
        #expect(Settings.searches.map(\.id) == ["eins"])
        // Going elsewhere ends it.
        controller.go(to: root.appending(path: "Quelle"))
        try await wait { !list.isFiltering && list.searchBar.isHidden && controller.sidebar.search == nil }
        #expect(search.usualName == "“a.txt”, " + Cove.text("Text and Code"))
    }

    /// A kept search has its own say about the subfolders, but only while it is there.
    @Test func aKeptSearchLeavesTheScopeAlone() async throws {
        defer { cleanUp() }
        list.mode = .list
        controller.go(to: root)
        try await wait { list.allItems.count == 3 }
        var search = SavedSearch(id: "eins", name: "Tief", folder: root.path, words: "a", isDeep: true, isInside: false, rules: .init())
        controller.look(for: search)
        #expect(list.searchesSubfolders && list.scope.selectedSegment == 1)
        controller.look(for: search)
        list.searchBar.close.performClick(nil)
        #expect(!list.searchesSubfolders && list.scope.selectedSegment == 0 && !list.isFiltering)
        controller.look(for: search)
        controller.go(to: root.appending(path: "Ziel"))
        #expect(!list.searchesSubfolders)
        // The other way round, and with a choice of the user in between.
        list.searchesSubfolders = true
        search.isDeep = false
        controller.look(for: search)
        #expect(!list.searchesSubfolders)
        list.endSearch()
        #expect(list.searchesSubfolders)
        controller.look(for: search)
        list.scope.selectedSegment = 0
        _ = list.scope.target?.perform(list.scope.action, with: nil)
        list.endSearch()
        #expect(!list.searchesSubfolders)
    }

    /// On a cloud drive files are only read when asked, and a kept search brings its drive back.
    @Test(.enabled(if: Rclone.find() != nil && ProcessInfo.processInfo.environment["COVE_DRIVES"] != nil)) func searchesOnACloudDrive() async throws {
        let place = FileManager.default.temporaryDirectory.appending(path: "CoveSearch-\(UUID().uuidString)", directoryHint: .isDirectory), cloud = place.appending(path: "cloud", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cloud.appending(path: "tief"), withIntermediateDirectories: true)
        try Data("das wort".utf8).write(to: cloud.appending(path: "tief/innen.txt")); try Data("x".utf8).write(to: cloud.appending(path: "wort.txt"))
        let config = place.appending(path: "rclone.conf")
        try Data("[Suche]\ntype = alias\nremote = \(cloud.path)\n".utf8).write(to: config)
        let rclone = Rclone(tool: try #require(Rclone.find()), config: config, drives: CloudDrives.place, cache: place.appending(path: "cache"))
        CloudDrives.tested = rclone
        UserDefaults.standard.set(true, forKey: Settings.searchesInside)
        list.adoptSearch()
        let drive = CloudDrives.place.appending(path: "Suche", directoryHint: .isDirectory)
        defer {
            CloudDrives.tested = nil
            UserDefaults.standard.removeObject(forKey: Settings.searchesInside)
            try? rclone.disconnect("Suche")
            if !rclone.isConnected("Suche") {
                chmod(drive.path, 0o700)
                try? FileManager.default.removeItem(at: CloudDrives.place)
                try? FileManager.default.removeItem(at: place)
            }
            cleanUp()
        }
        list.mode = .list
        controller.go(to: root)
        try await wait { list.allItems.count == 3 }
        #expect(list.searchesInside)

        // The drive is not connected yet.
        #expect(CloudDrives.missingDrive(for: drive) == "Suche")
        controller.look(for: SavedSearch(id: "eins", name: "Wort", folder: drive.path, words: "wort", isDeep: true, isInside: false, rules: .init()))
        for _ in 0..<1000 where list.filter.isEmpty || list.shownRoot.isEmpty || list.isSearching { try await Task.sleep(for: .milliseconds(20)) }
        #expect(rclone.isConnected("Suche"))
        #expect(list.shownRoot.map(\.url.lastPathComponent) == ["wort.txt"])

        // Off there, although it is on everywhere else, until someone asks for it. That is not kept.
        list.endSearch()
        #expect(!list.searchesInside && list.searchBar.inside.state == .off && list.searchBar.inside.toolTip?.contains("\n") == true)
        list.filter = "wort"
        list.searchesSubfolders = true
        try await wait { !list.isSearching && list.shownRoot.count == 1 }
        list.searchBar.inside.performClick(nil)
        try await wait { !list.isSearching && list.shownRoot.count == 2 }
        list.searchBar.inside.performClick(nil)
        #expect(UserDefaults.standard.bool(forKey: Settings.searchesInside))
        controller.go(to: root)
        #expect(list.searchesInside && list.searchBar.inside.toolTip?.contains("\n") == false)
        try await wait { list.allItems.count == 3 }
    }

    /// In a narrow pane the choices take several rows.
    @Test func theSearchBarFitsIntoTwoPanes() async throws {
        defer { cleanUp() }
        list.mode = .list
        controller.go(to: root)
        try await wait { list.allItems.count == 3 }
        controller.toggleTwoPanes(nil)
        let list = controller.list
        list.filter = "a"
        controller.window?.layoutIfNeeded()
        let bar = list.searchBar
        try await wait { controller.window?.layoutIfNeeded(); return bar.frame.height > 40 }
        #expect(bar.subviews.allSatisfy { bar.bounds.contains($0.frame) } && list.outline.enclosingScrollView!.frame.maxY <= bar.frame.minY + 1)
        for (index, part) in bar.subviews.enumerated() { for other in bar.subviews.dropFirst(index + 1) { #expect(!part.frame.intersects(other.frame), "\(part) \(other)") } }
        snapshot("search-panes")
    }
}
