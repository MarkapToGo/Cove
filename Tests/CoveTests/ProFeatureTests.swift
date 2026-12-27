import AppKit
import SwiftUI
import Testing
@testable import Cove
@testable import CoveCore

/// Archives, tags, the info window, columns, the queue, light mode and the folder chooser.
extension AppTests.PasteTests {
    private var list: FolderViewController { controller.panes[0].list }
    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appending(path: path).path) }

    /// A picture for looking at, only when asked for.
    private func snapshot(_ view: NSView?, _ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["COVE_PICTURES"], let view, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: name + ".png"))
    }

    @Test func compressAndUnpackFromTheMenu() async throws {
        defer { cleanUp(); FileChanges.shared.clearHistory() }
        try await wait { list.allItems.count == 2 }
        list.reveal(["a.txt", "b.txt"].map { root.appending(path: "Ziel/\($0)") })
        try await wait { list.selectedItems.count == 2 }
        list.compressSelection(nil)
        let zip = Cove.text("Archive") + ".zip"
        try await wait { exists("Ziel/" + zip) && list.selectedItems.map(\.name) == [zip] }
        list.unpackSelection(nil)
        // The folder is selected at the very end. Before that, there is nothing to undo yet.
        try await wait { exists("Ziel/" + Cove.text("Archive") + "/a.txt") && list.selectedItems.map(\.name) == [Cove.text("Archive")] }
        #expect(text("Ziel/a.txt") == "alt")
        FileChanges.shared.undo(window: nil)
        try await wait { !exists("Ziel/" + Cove.text("Archive")) }
        #expect(exists("Ziel/" + zip))
    }

    @Test func tagsShowInEveryView() async throws {
        defer { cleanUp(); FileChanges.shared.clearHistory(); list.mode = .list }
        list.mode = .list
        try await wait { list.allItems.count == 2 }
        let file = root.appending(path: "Ziel/a.txt"), red = try #require(Tag.standard.first), node = try #require(list.root.children?.first)
        #expect(red.color == .red && !red.name.isEmpty)
        list.view.layoutSubtreeIfNeeded()
        await FileChanges.shared.toggle(red, on: [file], window: nil)
        #expect(Tag.of(file) == [red])
        #expect((list.nameCell(of: node) as? FileCell)?.dots?.tags == [red])
        list.mode = .icons
        list.view.layoutSubtreeIfNeeded()
        try await wait { (list.nameCell(of: node) as? IconItem)?.dots.tags == [red] }
        list.mode = .columns
        list.view.layoutSubtreeIfNeeded()
        #expect((list.nameCell(of: node) as? FileCell)?.dots?.tags == [red])
        // Typing the tag's name finds the file.
        list.filter = red.name
        #expect(list.shownRoot.map { $0.url.lastPathComponent } == ["a.txt"])
        list.filter = ""
        // The same tag again takes it away, for all.
        await FileChanges.shared.toggle(red, on: [file], window: nil)
        #expect(Tag.of(file).isEmpty && (list.nameCell(of: node) as? FileCell)?.dots?.tags == [])
        FileChanges.shared.undo(window: nil)
        try await wait { Tag.of(file) == [red] }
    }

    @Test func foldersReadWhileRenamingAreShown() async throws {
        defer { cleanUp() }
        let list = controller.list
        func escape() { (controller.window?.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:))) }
        controller.go(to: root)
        try await wait { list.shownRoot.contains { $0.url.lastPathComponent == "Quelle" } }
        // Unfolded, and another name is typed before its files are there.
        let source = try #require(list.shownRoot.first { $0.url.lastPathComponent == "Quelle" }), target = try #require(list.shownRoot.first { $0.url.lastPathComponent == "Ziel" })
        list.outline.expandItem(source)
        list.outline.selectRowIndexes([list.outline.row(forItem: target)], byExtendingSelection: false)
        list.renameSelection(nil)
        try await wait { !source.isReading }
        escape()
        try await wait { source.children?.isEmpty == false }

        // A new folder opens its column while its name is typed.
        list.mode = .columns
        controller.newFolder(nil)
        try await wait { controller.window?.firstResponder is NSTextView }
        let made = try #require(list.columns.columns.last?.node)
        try await wait { !made.isReading }
        escape()
        try await wait { made.children != nil }
        list.reveal(await FileChanges.shared.transfer([root.appending(path: "Quelle/a.txt")], to: made.url, move: false, window: nil))
        try await wait { made.children?.count == 1 }
    }

    @Test func columnsOpenOneAfterTheOther() async throws {
        defer { cleanUp(); list.mode = .list; FileChanges.shared.clearHistory() }
        try FileManager.default.createDirectory(at: root.appending(path: "Quelle/Innen"), withIntermediateDirectories: true)
        try Data("tief".utf8).write(to: root.appending(path: "Quelle/Innen/tief.txt"))
        controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 600), display: false)
        controller.go(to: root)
        try await wait { list.allItems.count == 3 }
        list.mode = .columns
        let columns = list.columns
        func select(_ name: String, in index: Int) throws {
            let column = columns.columns[index], row = try #require(column.nodes.firstIndex { $0.url.lastPathComponent == name })
            column.table.selectRowIndexes([row], byExtendingSelection: false)
        }
        #expect(columns.columns.count == 1 && list.workFolder.lastPathComponent == root.lastPathComponent)
        try select("Quelle", in: 0)
        try await wait { columns.columns.count == 2 && columns.columns[1].nodes.count == 3 }
        #expect(list.selectedItems.map(\.name) == ["Quelle"] && list.workFolder.lastPathComponent == "Quelle")
        try select("Innen", in: 1)
        try await wait { columns.columns.count == 3 && columns.columns[2].nodes.count == 1 }
        try select("tief.txt", in: 2)
        #expect(list.selectedItems.map(\.name) == ["tief.txt"])
        list.view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        snapshot(controller.window?.contentView, "columns")

        // New things land in the last open folder and show up there.
        try Data("neu".utf8).write(to: root.appending(path: "Quelle/Innen/zwei.txt"))
        try await wait { columns.columns[2].nodes.count == 2 }
        #expect(list.selectedItems.map(\.name) == ["tief.txt"], "the selection stays")
        controller.paste(nil)
        try await wait { exists("Quelle/Innen/a.txt") && exists("Quelle/Innen/b.txt") }

        // Another folder in the first column closes the ones to its right.
        try select("Ziel", in: 0)
        try await wait { columns.columns.count == 2 && columns.columns[1].nodes.count == 2 }
        // A folder that goes away takes its column with it.
        await FileChanges.shared.moveToTrash([root.appending(path: "Ziel")], window: nil)
        try await wait { columns.columns.count == 1 && list.allItems.count == 2 }
    }

    @Test func infoShowsAndChanges() async throws {
        defer { cleanUp(); FileChanges.shared.clearHistory() }
        let file = root.appending(path: "Ziel/a.txt"), item = try #require(DirectoryReader.item(at: file)), info = ItemInfo([item])
        defer { info.close() }
        try await wait { info.size?.bytes == 3 }
        #expect(info.facts?.isMine == true && info.facts?.isLocked == false)
        info.set(.locked(true))
        try await wait { info.facts?.isLocked == true }
        info.set(.locked(false))
        try await wait { info.facts?.isLocked == false }
        info.newTag = "Steuer"
        info.addTag()
        try await wait { info.tags.map(\.name) == ["Steuer"] }
        let host = NSHostingView(rootView: InfoView(info: info))
        host.frame = NSRect(x: 0, y: 0, width: 370, height: 620)
        host.layoutSubtreeIfNeeded()
        snapshot(host, "info")
        let folder = ItemInfo([try #require(DirectoryReader.item(at: root.appending(path: "Quelle"))), item])
        defer { folder.close() }
        try await wait { folder.size?.bytes == 9 }
    }

    @Test func bigCopiesWaitForEachOther() async throws {
        defer { cleanUp() }
        let changes = FileChanges.shared
        @Sendable func slow(_ stop: FileOperations.Cancellation) -> FileOperations.Outcome {
            while !stop.isCancelled { usleep(5000) }
            return .init()
        }
        let first = Task { await changes.run("eins", count: 1, nil, inLine: true) { stop, _ in slow(stop) } }
        try await wait { changes.activities.count == 1 }
        let second = Task { await changes.run("zwei", count: 1, nil, inLine: true) { stop, _ in slow(stop) } }
        let third = Task { await changes.run("drei", count: 1, nil, inLine: true) { stop, _ in slow(stop) } }
        try await wait { changes.activities.count == 3 }
        #expect(changes.activities.map(\.isWaiting) == [false, true, true])
        // One that does not have to copy never waits.
        _ = await changes.run("sofort", count: 1, nil) { _, _ in .init() }
        try await wait { list.view.window == nil || changes.activities.allSatisfy(\.isVisible) }
        let host = NSHostingView(rootView: ActivityList())
        host.frame = NSRect(x: 0, y: 0, width: 360, height: 240)
        host.layoutSubtreeIfNeeded()
        snapshot(host, "queue")
        // The next one starts by itself, any other on request.
        let waiting = changes.activities[1], last = changes.activities[2]
        last.startNow()
        #expect(!last.isWaiting && waiting.isWaiting)
        changes.activities[0].cancellation.cancel()
        _ = await first.value
        try await wait { !waiting.isWaiting }
        waiting.isPaused = true
        #expect(waiting.isPaused)
        waiting.cancellation.cancel()
        last.cancellation.cancel()
        _ = await second.value
        _ = await third.value
        #expect(changes.activities.isEmpty)
    }

    @Test func durationsAreRounded() {
        #expect(FileChanges.Activity.duration(12).contains("15"))
        #expect(FileChanges.Activity.duration(61).contains("2"))
        #expect(FileChanges.Activity.duration(1).contains("5"))
    }

    @Test func cuttingCanBeSwitchedOff() async throws {
        defer { cleanUp(); UserDefaults.standard.removeObject(forKey: Settings.cutting) }
        try await wait { list.allItems.count == 2 }
        list.reveal([root.appending(path: "Ziel/a.txt")])
        try await wait { list.selectedItems.count == 1 }
        UserDefaults.standard.set(false, forKey: Settings.cutting)
        list.cut(nil)
        #expect(!NSPasteboard.forFiles.isCut)
        list.mode = .icons
        defer { list.mode = .list }
        let menu = NSMenu()
        list.icons.clickedIndex = 0
        list.menuNeedsUpdate(menu)
        #expect(menu.item(withTitle: Cove.text("Cut")) == nil && menu.item(withTitle: Cove.text("Compress")) != nil)
        UserDefaults.standard.removeObject(forKey: Settings.cutting)
        list.menuNeedsUpdate(menu)
        #expect(menu.item(withTitle: Cove.text("Cut")) != nil)
    }

    @Test func lightAndDark() async throws {
        defer { cleanUp(); UserDefaults.standard.removeObject(forKey: Settings.appearance); Settings.applyLook() }
        Settings.applyLook()
        #expect(NSApp.appearance?.name == .darkAqua)
        UserDefaults.standard.set("light", forKey: Settings.appearance)
        Settings.applyLook()
        #expect(NSApp.appearance?.name == .aqua)
        try await wait { list.allItems.count == 2 }
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        snapshot(controller.window?.contentView, "light")
        UserDefaults.standard.set("system", forKey: Settings.appearance)
        Settings.applyLook()
        #expect(NSApp.appearance == nil)
    }

    @Test func ownFolderChooser() async throws {
        defer { cleanUp() }
        let chooser = FolderChooser(.folders, title: "Ordner hinzufügen", button: "Hinzufügen", allowsSeveral: true, start: root)
        await chooser.load()
        #expect(chooser.entries.map(\.name) == ["Quelle", "trash", "Ziel"], "only folders")
        #expect(chooser.choice == [root], "nothing chosen means this folder")
        chooser.selection = [chooser.entries[0].url, chooser.entries[2].url]
        #expect(chooser.choice.map(\.lastPathComponent) == ["Quelle", "Ziel"])
        let host = NSHostingView(rootView: FolderChooserView(chooser: chooser))
        host.frame = NSRect(x: 0, y: 0, width: 640, height: 440)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        snapshot(host, "chooser")
        chooser.open([chooser.entries[0].url])
        try await wait { chooser.folder.lastPathComponent == "Quelle" && chooser.entries.isEmpty }
        chooser.goBack()
        try await wait { chooser.entries.count == 3 && !chooser.canGoBack }
        // A new folder is chosen, also inside a linked folder and while something is searched.
        let link = root.appending(path: "Verweis", directoryHint: .notDirectory)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appending(path: "Ziel"))
        let linked = FolderChooser(.folders, title: "", button: "", start: root.appending(path: "Verweis", directoryHint: .isDirectory))
        await linked.load()
        linked.filter = "zzz"
        await linked.newFolder(window: nil)
        #expect(linked.choice.count == 1 && linked.choice.first?.lastPathComponent == linked.entries.first?.url.lastPathComponent)
        let apps = FolderChooser(.apps, title: "", button: "")
        await apps.load()
        #expect(apps.choice.isEmpty && apps.entries.contains { $0.url.pathExtension == "app" })
        var chosen: [URL]?
        apps.onDone = { chosen = $0 }
        let app = try #require(apps.entries.first { $0.url.pathExtension == "app" })
        apps.open([app.url])
        #expect(chosen == [app.url])
    }
}
