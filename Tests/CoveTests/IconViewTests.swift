import AppKit
import Testing
@testable import Cove
@testable import CoveCore

extension AppTests {
    @MainActor @Suite(.serialized)
    struct IconViewTests {
        let root: URL
        let folder = FolderViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)

        /// 0 Ordner, then 1–11: datei 01.txt … datei 11.txt. Four columns.
        init() async throws {
            root = URL(filePath: DirectoryReader.canonicalPath(FileManager.default.temporaryDirectory)).appending(path: "cove-icons-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root.appending(path: "Ordner"), withIntermediateDirectories: true)
            for number in 1...11 { try Data("x".utf8).write(to: root.appending(path: String(format: "datei %02d.txt", number))) }
            window.isReleasedWhenClosed = false
            window.contentViewController = folder
            window.setContentSize(NSSize(width: 500, height: 480))
            folder.outline.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
            folder.mode = .icons
            folder.show(root)
            try await wait { folder.iconNodes.count == 12 }
            window.layoutIfNeeded()
            window.makeFirstResponder(folder.icons)
        }

        func cleanUp() {
            folder.stop()
            window.contentViewController = nil
            window.close()
            try? FileManager.default.removeItem(at: root)
        }

        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<250 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
            #expect(condition(), "waited too long")
        }

        func press(_ code: UInt16, _ letters: String = "", _ flags: NSEvent.ModifierFlags = []) {
            folder.icons.keyDown(with: NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: letters, charactersIgnoringModifiers: letters, isARepeat: false, keyCode: code
            )!)
        }

        var selected: [Int] { folder.icons.selectionIndexPaths.map(\.item).sorted() }

        @Test func arrowKeysAndTyping() async throws {
            defer { cleanUp() }
            let columns = folder.iconLayout.grid.columns
            #expect(columns > 2 && columns < 6)
            press(125)
            #expect(selected == [0], "the first press selects the first item")
            press(125)
            #expect(selected == [columns])
            press(124, "", .shift)
            press(124, "", .shift)
            #expect(selected == [columns, columns + 1, columns + 2])
            press(123, "", .shift)
            #expect(selected == [columns, columns + 1], "going back shrinks the selection")
            press(126)
            #expect(selected == [1])
            for letter in "datei 07" { press(letter == " " ? 49 : 0, String(letter)) }
            #expect(selected == [7], "a space is part of the name while typing")
        }

        @Test func selectionSurvivesChangesAndSwitching() async throws {
            defer { cleanUp() }
            press(125)
            for letter in "datei 05" { press(letter == " " ? 49 : 0, String(letter)) }
            try Data("x".utf8).write(to: root.appending(path: "aaa.txt"))
            folder.reload()
            try await wait { folder.iconNodes.count == 13 }
            #expect(selected == [6], "same file, one place further")
            folder.mode = .list
            #expect(folder.outline.selectedRowIndexes == [6])
            #expect(window.firstResponder === folder.outline, "the keyboard follows")
            folder.outline.selectRowIndexes([2, 3], byExtendingSelection: false)
            folder.mode = .icons
            #expect(selected == [2, 3])
            folder.iconSide = 128
            #expect(selected == [2, 3])
            #expect(folder.iconLayout.grid.columns < 5)
        }

        @Test func renamingInPlace() async throws {
            defer { cleanUp() }
            folder.reveal([root.appending(path: "datei 03.txt")])
            try await wait { selected == [3] }
            press(36, "\r")
            let editor = try #require(window.firstResponder as? NSTextView)
            #expect((editor.string as NSString).substring(with: editor.selectedRange()) == "datei 03", "the ending is not selected")
            editor.insertText("neu", replacementRange: editor.selectedRange())
            window.makeFirstResponder(folder.icons)
            try await wait { FileManager.default.fileExists(atPath: root.appending(path: "neu.txt").path) }
            try await wait { folder.iconNodes.contains { $0.item?.name == "neu.txt" } && selected.map { folder.iconNodes[$0].item?.name } == ["neu.txt"] }
        }

        @Test func drops() async throws {
            defer { cleanUp() }
            let file = root.appending(path: "datei 01.txt"), all: NSDragOperation = [.copy, .move, .generic]
            func verdict(_ urls: [URL], _ mask: NSDragOperation, on index: Int) -> (NSDragOperation, NSCollectionView.DropOperation) {
                var path = IndexPath(item: index, section: 0) as NSIndexPath
                var kind = NSCollectionView.DropOperation.on
                let result = withUnsafeMutablePointer(to: &path) {
                    folder.collectionView(folder.icons, validateDrop: FakeDrag(urls, mask), proposedIndexPath: AutoreleasingUnsafeMutablePointer($0), dropOperation: &kind)
                }
                return (result, kind)
            }
            #expect(verdict([file], all, on: 0) == (.move, .on), "onto a folder")
            #expect(verdict([file], all, on: 4) == ([], .before), "onto a file means this folder, where it already is")
            #expect(verdict([file], .copy, on: 4) == (.copy, .before))
            #expect(verdict([root.appending(path: "Ordner")], all, on: 0).0 == [], "not into itself")

            #expect(folder.collectionView(folder.icons, acceptDrop: FakeDrag([file], all), indexPath: IndexPath(item: 0, section: 0), dropOperation: .on))
            try await wait { FileManager.default.fileExists(atPath: root.appending(path: "Ordner/datei 01.txt").path) && folder.iconNodes.count == 11 }
        }

        @Test func largeFolderIsQuick() async throws {
            defer { cleanUp() }
            let big = root.appending(path: "Ordner")
            for number in 0..<20_000 { _ = FileManager.default.createFile(atPath: big.appending(path: "\(number).txt").path, contents: nil) }
            folder.show(big)
            try await wait { folder.iconNodes.count == 20_000 }
            let start = ContinuousClock.now
            folder.icons.reloadData()
            window.layoutIfNeeded()
            window.displayIfNeeded()
            let shown = ContinuousClock.now - start
            press(119)
            window.layoutIfNeeded()
            let jumped = ContinuousClock.now - start - shown
            press(0, "7")
            let typed = ContinuousClock.now - start - shown - jumped
            print("20,000 icons: shown \(shown), jump to end \(jumped), type a letter \(typed)")
            #expect(folder.icons.visibleItems().count < 100, "only what is on screen is built")
            #expect(shown < .milliseconds(500) && jumped < .milliseconds(500) && typed < .milliseconds(500))
        }
    }

    @MainActor @Suite(.serialized)
    struct TabTests {
        @Test func tabsOpenNextToEachOtherAndCloseTogether() async throws {
            let app = AppDelegate()
            app.application(NSApplication.shared, open: [URL(filePath: "/usr/", directoryHint: .isDirectory)])
            func tabs() -> [NSWindow] { NSApplication.shared.windows.filter { $0.windowController is BrowserWindowController && $0.isVisible || $0.tabGroup != nil && $0.windowController is BrowserWindowController } }
            let first = try #require(tabs().first?.windowController as? BrowserWindowController)
            first.onOpenInTabs?([URL(filePath: "/usr/bin/"), URL(filePath: "/usr/lib/")])
            let group = try #require(first.window?.tabGroup)
            #expect(group.windows.compactMap { ($0.windowController as? BrowserWindowController)?.folder.path } == ["/usr", "/usr/bin", "/usr/lib"])
            #expect(group.selectedWindow === group.windows.last)
            first.newWindowForTab(nil)
            #expect(group.windows.compactMap { ($0.windowController as? BrowserWindowController)?.folder.path } == ["/usr", "/usr", "/usr/bin", "/usr/lib"], "next to its own tab")
            let last = try #require(group.windows.last?.windowController as? BrowserWindowController)
            last.showAsIcons(nil)
            #expect(last.viewMode == .icons)
            last.closeAllTabs(nil)
            for _ in 0..<100 where tabs().contains(where: { $0.isVisible }) { try await Task.sleep(for: .milliseconds(20)) }
            #expect(!tabs().contains { $0.isVisible })
        }
    }
}

extension AppTests.IconViewTests {
    @Test func filtering() async throws {
        defer { cleanUp() }
        folder.reveal([root.appending(path: "datei 10.txt")])
        try await wait { !selected.isEmpty }
        folder.filter = "datei 1"
        #expect(folder.iconNodes.compactMap { $0.item?.name } == ["datei 01.txt", "datei 10.txt", "datei 11.txt"])
        #expect(selected == [1], "the selection stays on its file")
        folder.mode = .list
        #expect(folder.outline.numberOfRows == 3)
        try Data("x".utf8).write(to: root.appending(path: "datei 12.txt"))
        folder.reload()
        try await wait { folder.outline.numberOfRows == 4 }
        folder.show(root.appending(path: "Ordner"))
        #expect(folder.filter.isEmpty, "another folder starts unfiltered")
        try await wait { folder.outline.numberOfRows == 0 }
    }

    @Test func editingThePath() async throws {
        defer { cleanUp() }
        var went: [URL] = [], revealed: [URL] = []
        folder.onOpenFolder = { went.append($0) }
        folder.onRevealFile = { revealed.append($0) }
        func type(_ path: String, _ command: Selector) throws {
            if !folder.pathBar.isEditing { folder.pathBar.edit() }
            let editor = try #require(window.firstResponder as? NSTextView)
            editor.insertText(path, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            editor.doCommand(by: command)
        }
        folder.pathBar.edit()
        #expect((window.firstResponder as? NSTextView)?.string == root.path)
        try type("Ordner", #selector(NSResponder.insertNewline(_:)))
        try await wait { went.map(\.lastPathComponent) == ["Ordner"] }
        #expect(!folder.pathBar.isEditing && window.firstResponder === folder.icons)
        try type("datei 02.txt", #selector(NSResponder.insertNewline(_:)))
        try await wait { revealed.map(\.lastPathComponent) == ["datei 02.txt"] }
        try type("gibt es nicht", #selector(NSResponder.insertNewline(_:)))
        try await Task.sleep(for: .milliseconds(150))
        #expect(folder.pathBar.isEditing && went.count == 1, "a wrong path can be corrected")
        try type("ord", #selector(NSResponder.insertTab(_:)))
        try await wait { (window.firstResponder as? NSTextView)?.string == "Ordner/" }
        (window.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(!folder.pathBar.isEditing && went.count == 1)
    }
}

extension AppTests.IconViewTests {
    @Test func foldersOnTopCanBeTurnedOff() async throws {
        defer { UserDefaults.standard.removeObject(forKey: Settings.foldersOnTop); cleanUp() }
        #expect(folder.iconNodes.first?.item?.name == "Ordner")
        UserDefaults.standard.set(false, forKey: Settings.foldersOnTop)
        folder.adoptFoldersOnTop()
        try await wait { folder.iconNodes.last?.item?.name == "Ordner" }
    }
}
