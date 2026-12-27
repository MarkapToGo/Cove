import AppKit
import Testing
@testable import Cove
@testable import CoveCore

/// Two panes, the drawer and quick jump, in the real window of the paste tests.
extension AppTests.PasteTests {
    private func ready(_ pane: Pane, _ count: Int) async throws { try await wait { pane.list.allItems.count == count } }

    @Test func twoPanes() async throws {
        defer { cleanUp() }
        let first = controller.panes[0]
        try await ready(first, 2)
        controller.toggleTwoPanes(nil)
        #expect(controller.panes.count == 2 && controller.active === first)
        let second = controller.panes[1]
        try await ready(second, 2)
        controller.window?.makeFirstResponder(second.list.activeView)
        #expect(controller.active === second, "the pane with the keyboard is the one in use")
        controller.go(to: root.appending(path: "Quelle"))
        #expect(first.history.current.lastPathComponent == "Ziel" && second.history.current.lastPathComponent == "Quelle")
        #expect(controller.window?.title == "Quelle")
        controller.window?.makeFirstResponder(first.list.activeView)
        func hidesKind(_ list: FolderViewController) -> Bool { list.outline.tableColumn(withIdentifier: .init("kind"))?.isHidden == true }
        #expect(hidesKind(first.list) && hidesKind(second.list))
        let fresh = FolderViewController()
        fresh.loadViewIfNeeded()
        #expect(!hidesKind(fresh), "a new window shows all columns")
        #expect(controller.window?.title == "Ziel" && second.list.isDimmed && !first.list.isDimmed)

        // Copy, then move, a file with a free name into the other pane.
        try Data("eins".utf8).write(to: root.appending(path: "Quelle/eins.txt"))
        second.list.reveal([root.appending(path: "Quelle/eins.txt")])
        try await wait { second.list.selectedItems.map(\.name) == ["eins.txt"] }
        controller.window?.makeFirstResponder(second.list.activeView)
        controller.copyToOtherPane(nil)
        try await wait { text("Ziel/eins.txt") == "eins" && idle() }
        #expect(text("Quelle/eins.txt") == "eins")
        try FileManager.default.removeItem(at: root.appending(path: "Ziel/eins.txt"))
        controller.moveToOtherPane(nil)
        try await wait { text("Ziel/eins.txt") == "eins" && idle() }
        #expect(text("Quelle/eins.txt") == nil)

        controller.toggleTwoPanes(nil)
        #expect(controller.panes.count == 1 && controller.panes[0] === second, "the pane in use stays")
        #expect(!hidesKind(second.list))
        controller.copyToOtherPane(nil)
    }

    @Test func eachPaneNavigatesOnItsOwn() async throws {
        defer { cleanUp() }
        let first = controller.panes[0]
        try await ready(first, 2)
        controller.showAsList(nil)
        #expect(first.list.header.isHidden, "one pane needs no bar of its own")
        controller.toggleTwoPanes(nil)
        let second = controller.panes[1]
        #expect(!first.list.header.isHidden && !second.list.header.isHidden)
        second.list.header.onAction?(.up)
        #expect(controller.active === second && second.history.current.lastPathComponent == root.lastPathComponent)
        #expect(first.history.current.lastPathComponent == "Ziel" && !first.history.canGoBack)
        second.list.header.onAction?(.icons)
        #expect(second.list.mode == .icons && first.list.mode == .list)
        first.list.header.onAction?(.up)
        #expect(controller.active === first && first.history.current.lastPathComponent == root.lastPathComponent)
        second.list.header.onAction?(.back)
        #expect(second.history.current.lastPathComponent == "Ziel" && first.history.current.lastPathComponent == root.lastPathComponent)
        #expect(second.list.header.title.stringValue == "Ziel" && first.list.header.title.stringValue != "Ziel")
        first.list.header.onAction?(.close)
        #expect(controller.panes.count == 1 && controller.active === second && second.list.header.isHidden)
        controller.showAsList(nil)
    }

    @Test func openingBesideAndSendingFromTheContextMenu() async throws {
        defer { cleanUp() }
        let first = controller.panes[0]
        try await ready(first, 2)
        first.list.onOpenBeside?(root.appending(path: "Quelle"))
        #expect(controller.panes.count == 2 && controller.active === first)
        let second = controller.panes[1]
        #expect(second.history.current.lastPathComponent == "Quelle" && !second.history.canGoBack)
        first.list.onOpenBeside?(root)
        #expect(controller.panes.count == 2 && second.history.current.path == root.path, "an open second pane is used again")
        // A right-click in the pane that is not in use still sends from there.
        try Data("eins".utf8).write(to: root.appending(path: "eins.txt"))
        second.list.onSendAcross?([root.appending(path: "eins.txt")], true)
        try await wait { text("Ziel/eins.txt") == "eins" && idle() }
        #expect(text("eins.txt") == nil)
    }

    @Test func renamingManyWithPreviewAndUndo() async throws {
        defer { cleanUp() }
        let pane = controller.panes[0], panel = controller.drawer.rename
        try await ready(pane, 2)
        pane.list.reveal(["a.txt", "b.txt"].map { root.appending(path: "Ziel/\($0)") })
        try await wait { pane.list.selectedItems.count == 2 }
        controller.openRename(nil)
        #expect(!panel.button.isEnabled, "nothing would change yet")
        func type(_ value: String, _ field: Int) {
            panel.fields[field].stringValue = value
            panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        }
        type("a", 0)
        type("b", 1)
        #expect(panel.newNames == ["b.txt", "b.txt"] && !panel.button.isEnabled, "two equal names are refused")
        type("Bild a", 1)
        #expect(panel.newNames == ["Bild a.txt", "b.txt"] && panel.button.isEnabled)
        #expect(try names() == ["a.txt", "b.txt"], "a preview changes nothing")
        #expect(panel.button.keyEquivalent.isEmpty, "Return in the list must not rename many")
        _ = panel.control(panel.fields[1], textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        try await wait { (try? names()) == ["Bild a.txt", "b.txt"] && idle() }
        controller.window?.makeFirstResponder(pane.list.activeView)
        FileChanges.shared.undo(window: controller.window)
        try await wait { (try? names()) == ["a.txt", "b.txt"] && idle() }
    }

    /// Found files can have the same name, as each is in a folder of its own.
    @Test func renamesEqualNamesInDifferentFolders() async throws {
        defer { cleanUp() }
        try Data().write(to: root.appending(path: "a neu.txt"))
        let list = controller.list, panel = controller.drawer.rename
        list.mode = .list
        controller.go(to: root)
        try await wait { list.allItems.count == 4 }
        list.filter = "a.txt"
        list.searchesSubfolders = true
        try await wait { !list.isSearching && list.shownRoot.count == 2 }
        list.outline.selectAll(nil)
        controller.openRename(nil)
        panel.fields[0].stringValue = "a"
        panel.fields[1].stringValue = "a neu"
        panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        #expect(panel.newNames == ["a neu.txt", "a neu.txt"] && panel.button.isEnabled)
        _ = panel.control(panel.fields[1], textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        try await wait { ["Quelle", "Ziel"].allSatisfy { FileManager.default.fileExists(atPath: root.appending(path: $0 + "/a neu.txt").path) } && FileChanges.shared.activities.isEmpty }
    }

    @Test func folderSizesInTheDrawer() async throws {
        defer { cleanUp() }
        try Data(count: 5000).write(to: root.appending(path: "Quelle/groß.bin"))
        controller.go(to: root)
        try await ready(controller.panes[0], 3)
        controller.openFolderSizes(nil)
        // Two folders with two 3-byte files each, and the large file.
        try await wait { controller.drawer.sizes.total == (5012, true) }
    }

    @Test func quickJumpFindsFoldersAndCommands() async throws {
        defer { cleanUp() }
        let window = try #require(controller.window)
        try await ready(controller.panes[0], 2)
        let before = NSApp.mainMenu
        defer { NSApp.mainMenu = before }
        var went: [URL] = []
        let jump = QuickJump.shared
        jump.open(over: window, folder: root, nearby: [("Brunnen", root.appending(path: "Quelle"))], places: [("Schreibtisch", .desktopDirectory)]) { url, _ in went.append(url) }
        func field(in view: NSView) -> NSTextField? { view.subviews.lazy.compactMap { ($0 as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? field(in: $0) }.first }
        let input = try #require(window.childWindows?.first?.contentView.flatMap(field))
        // Some folders are shown with a translated name. Both names find them.
        for typed in ["brunn", "quel"] {
            input.stringValue = typed
            jump.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            #expect(jump.shown.first?.title == "Brunnen")
        }
        _ = jump.control(input, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(went.map(\.lastPathComponent) == ["Quelle"] && window.childWindows?.isEmpty != false)
    }
}
