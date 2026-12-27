import AppKit
@testable import Cove
@testable import CoveCore
import Testing

extension AppTests {
    @MainActor @Suite(.serialized)
    struct SidebarOrderTests {
        private func wait(_ condition: () -> Bool) async throws { try await AppTests.PasteTests.wait(condition) }
        private func titles(_ browser: BrowserWindowController) -> [String] {
            func all(in view: NSView) -> [PlaceCell] { view.subviews.flatMap { ($0 as? PlaceCell).map { [$0] } ?? all(in: $0) } }
            browser.window?.layoutIfNeeded()
            return all(in: browser.sidebar.view).sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }.compactMap { $0.textField?.stringValue }
        }
        private func reset() {
            for key in ["SidebarOrder", "LocationOrder", "HiddenLocations", Settings.recents, "FolderUse", "RecentFolders", Settings.trash, Settings.terminalButton, Settings.archives] { UserDefaults.standard.removeObject(forKey: key) }
            RecentFolders.clear()
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
        }

        @Test func everythingCanMove() async throws {
            reset()
            let browser = BrowserWindowController(folder: FileManager.default.temporaryDirectory)
            defer { browser.window?.close(); reset() }
            browser.window?.setContentSize(NSSize(width: 1000, height: 1500))
            let favorites = Settings.Part.favorites.title, locations = Settings.Part.locations.title, recents = Settings.Part.recents.title
            try await wait { titles(browser).first == favorites && titles(browser).contains(locations) }
            #expect(!titles(browser).contains(recents), "off until it is wanted")
            Settings.parts = [.locations, .recents, .favorites]
            try await wait { titles(browser).first == locations }

            // The Trash to the top, AirDrop away.
            let all = SidebarViewController.locations(connecting: []).map(\.id)
            Settings.arrangeLocations(["cove:trash"] + all.filter { $0 != "cove:trash" })
            try await wait { titles(browser).dropFirst().first == Cove.text("Trash") }
            let home = FileManager.default.displayName(atPath: NSHomeDirectory())
            #expect(titles(browser).contains(home))
            Settings.showLocation(URL.homeDirectory.path, false)
            try await wait { !titles(browser).contains(home) }
            #expect(SidebarViewController.locations(connecting: []).contains { $0.id == URL.homeDirectory.path }, "the settings still list it")
            Settings.showLocation(URL.homeDirectory.path, true)
            try await wait { titles(browser).contains(home) }
        }

        /// Drops on the sidebar itself, as after a real drag.
        @Test func draggingInTheSidebarArranges() async throws {
            reset()
            let browser = BrowserWindowController(folder: FileManager.default.temporaryDirectory), sidebar = browser.sidebar
            defer { browser.window?.close(); reset(); UserDefaults.standard.removeObject(forKey: "Favorites") }
            browser.window?.setContentSize(NSSize(width: 1000, height: 1500))
            func find(_ view: NSView) -> KeyOutlineView? { view as? KeyOutlineView ?? view.subviews.lazy.compactMap(find).first }
            let outline = try #require(find(sidebar.view))
            let favorites = Settings.Part.favorites.title, locations = Settings.Part.locations.title, trash = Cove.text("Trash")
            func row(_ title: String) -> Int { titles(browser).firstIndex(of: title) ?? -1 }
            /// Picks one row up and lets it go over another.
            func drag(_ title: String, over other: String) throws -> Bool {
                let item = try #require(outline.item(atRow: row(title))), target = try #require(outline.item(atRow: row(other)))
                let writer = try #require(sidebar.outlineView(outline, pasteboardWriterForItem: item) as? NSPasteboardItem), drag = FakeDrag([], .move)
                drag.draggingPasteboard.clearContents()
                drag.draggingPasteboard.writeObjects([writer])
                guard sidebar.outlineView(outline, validateDrop: drag, proposedItem: target, proposedChildIndex: NSOutlineViewDropOnItemIndex) == .move else { return false }
                // Where the sidebar moves the drop to: before the row, or behind the section.
                if let id = writer.types.first, id.rawValue.hasSuffix("section") { return sidebar.outlineView(outline, acceptDrop: drag, item: nil, childIndex: row(title) < row(other) ? outline.numberOfChildren(ofItem: nil) : 0) }
                return sidebar.outlineView(outline, acceptDrop: drag, item: outline.parent(forItem: target), childIndex: outline.childIndex(forItem: target))
            }
            try await wait { row(trash) > 0 }
            #expect(try drag(locations, over: FileManager.default.displayName(atPath: URL.downloadsDirectory.path)))
            try await wait { row(locations) == 0 && row(favorites) > 1 }
            #expect(try drag(locations, over: favorites))
            try await wait { row(favorites) == 0 }
            #expect(try drag(trash, over: "AirDrop"))
            try await wait { row(trash) == row(locations) + 1 && row("AirDrop") == row(trash) + 1 }
            #expect(try !drag(trash, over: favorites), "a location stays among the locations")
            let music = FileManager.default.displayName(atPath: URL.musicDirectory.path)
            #expect(try drag(music, over: FileManager.default.displayName(atPath: "/Applications")))
            try await wait { row(music) == 1 }
        }

        @Test func recentFoldersAppearWhenWanted() async throws {
            reset()
            let root = FileManager.default.temporaryDirectory.appending(path: "CoveRecent-\(UUID().uuidString)", directoryHint: .isDirectory)
            for name in ["Eins/Fotos", "Zwei/Fotos", "Weg"] { try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true) }
            defer { try? FileManager.default.removeItem(at: root) }
            for name in ["Eins/Fotos", "Zwei/Fotos", "Weg"] { RecentFolders.add(root.appending(path: name, directoryHint: .isDirectory)) }
            RecentFolders.add(.desktopDirectory)
            try FileManager.default.removeItem(at: root.appending(path: "Weg"))
            UserDefaults.standard.set(true, forKey: Settings.recents)
            let browser = BrowserWindowController(folder: root)
            defer { browser.window?.close(); reset() }
            browser.window?.setContentSize(NSSize(width: 1000, height: 1500))
            try await wait { titles(browser).contains(Settings.Part.recents.title) }
            let shown = titles(browser), desktop = FileManager.default.displayName(atPath: URL.desktopDirectory.path)
            #expect(shown.contains("Fotos – Eins") && shown.contains("Fotos – Zwei") && !shown.contains("Weg"))
            #expect(shown.count { $0 == desktop } == 1, "favorites are not repeated")
            RecentFolders.forget(root.appending(path: "Eins/Fotos", directoryHint: .isDirectory))
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
            try await wait { titles(browser).contains("Fotos") && !titles(browser).contains("Fotos – Eins") }
        }

        @Test func terminalButtonOnlyWhenWanted() {
            reset()
            defer { reset() }
            let bar = PathBar()
            bar.url = URL(filePath: "/Applications", directoryHint: .isDirectory)
            bar.frame = NSRect(x: 0, y: 0, width: 400, height: 24)
            #expect(bar.terminalButton.isHidden)
            UserDefaults.standard.set(true, forKey: Settings.terminalButton)
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
            bar.layoutSubtreeIfNeeded()
            #expect(!bar.terminalButton.isHidden && bar.terminalButton.frame.minX == bar.copyButton.frame.maxX)
            var opened: URL?
            bar.onTerminal = { opened = $0 }
            bar.terminalButton.performClick(nil)
            #expect(opened?.path == "/Applications")
        }

        /// What lies in a chosen folder comes along anyway. With thousands of chosen files this is still done at once.
        @Test func chosenArchiveItemsCountOnce() throws {
            let list = (0..<20_000).map { "./Bilder/\($0) type=file size=1\n" }.joined() + "./Bilder/Alt/x type=file size=1\n./Bilder2/y type=file size=1\n"
            let folders = try ArchiveItem.tree(fromList: list), pictures = try #require(folders.first { $0.name == "Bilder" }), other = try #require(folders.first { $0.name == "Bilder2" })
            let old = try #require(pictures.children.first { $0.name == "Alt" }), begin = ContinuousClock.now
            #expect(ArchiveWindowController.top(pictures.children).count == 20_001)
            #expect(ArchiveWindowController.top(pictures.children + old.children + other.children).count == 20_002)
            #expect(ArchiveWindowController.top([pictures, old] + old.children + other.children).map(\.path) == [pictures.path, other.children[0].path])
            #expect(begin.duration(to: .now) < .seconds(3))
        }

        @Test func archivesOpenAsChosen() async throws {
            reset()
            let root = FileManager.default.temporaryDirectory.appending(path: "CoveArchives-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let a = root.appending(path: "a.txt"), b = root.appending(path: "b.txt")
            for file in [a, b] { try Data("x".utf8).write(to: file) }
            #expect(FileOperations().compress([a, b], in: root, named: "Paket").failures.isEmpty)
            let zip = root.appending(path: "Paket.zip"), browser = BrowserWindowController(folder: root), list = browser.panes[0].list
            defer { browser.window?.close(); reset(); FileChanges.shared.clearHistory(); try? FileManager.default.removeItem(at: root) }
            #expect(Settings.archiveAction == .unpack)
            list.openArchives([zip])
            try await wait { FileManager.default.fileExists(atPath: root.appending(path: "Paket/a.txt").path) }

            // Looking inside is always in the menu, right below the two entries for opening. Only for archives.
            list.mode = .icons
            try await wait { list.allItems.count == 4 && list.icons.menu != nil }
            let menu = NSMenu(), look = Cove.text("Look Inside")
            let places = (0..<4).map { index in
                list.icons.clickedIndex = index
                list.menuNeedsUpdate(menu)
                return menu.items.firstIndex { $0.title == look }
            }
            #expect(places.compactMap(\.self) == [2])
            list.mode = .list

            UserDefaults.standard.set("look", forKey: Settings.archives)
            list.openArchives([zip])
            let window = try #require(ArchiveWindows.shared.open.first)
            try await wait { window.items.map(\.name) == ["a.txt", "b.txt"] && window.outline.numberOfRows == 2 }
            #expect(window.status.stringValue.contains("2"))
            if let folder = ProcessInfo.processInfo.environment["COVE_PICTURES"], let zip = ProcessInfo.processInfo.environment["COVE_ARCHIVE"] {
                let shown = ArchiveWindowController(URL(filePath: zip), onReveal: { _ in })
                try await wait { !shown.items.isEmpty }
                let view = try #require(shown.window?.contentView), image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                shown.window?.appearance = NSAppearance(named: .darkAqua)
                shown.window?.layoutIfNeeded()
                view.cacheDisplay(in: view.bounds, to: image)
                try image.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "archive.png"))
            }
            // Another program writes a new archive while the window is open.
            try FileManager.default.removeItem(at: zip)
            #expect(FileOperations().compress([a], in: root, named: "Paket").failures.isEmpty)
            list.openArchives([zip])
            try await wait { window.items.map(\.name) == ["a.txt"] && window.outline.numberOfRows == 1 }
            #expect(ArchiveWindows.shared.open.count == 1)
            window.close()
            #expect(ArchiveWindows.shared.open.isEmpty)
        }
    }
}
