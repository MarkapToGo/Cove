import AppKit
import Testing
@testable import Cove
@testable import CoveCore

/// Comparing the folders of two panes, and two files.
extension AppTests.PasteTests {
    private func snapshot(_ window: NSWindow?, _ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["COVE_PICTURES"], let view = window?.contentView?.superview else { return }
        window?.layoutIfNeeded()
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: name + ".png"))
    }

    private func write(_ path: String, _ content: String, days: Double = 0) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-86_400 * days)], ofItemAtPath: url.path)
    }

    @Test func comparesTwoPanes() async throws {
        defer { cleanUp(); FileChanges.shared.answer = nil }
        for side in ["Alt", "Neu"] {
            for index in 1...5 { try write("\(side)/gleich\(index).txt", "gleich \(index)", days: 3) }
            try write(side + "/config/server.toml", side == "Alt" ? "port = 25565\nspieler = 10\n" : "port = 25565\nspieler = 20\n", days: side == "Alt" ? 9 : 1)
        }
        try write("Alt/mods/weg.jar", "x"); try write("Neu/config/neu.json", "{}"); try write("Neu/neu.txt", "neu")
        controller.panes[0].list.mode = .list
        controller.go(to: root.appending(path: "Alt"))
        let compare = controller.drawer.compare
        controller.compareFolders(nil)
        #expect(compare.again.title == Cove.text("Two Panes") && compare.result == nil && !compare.hint.stringValue.isEmpty)
        compare.again.performClick(nil)
        #expect(controller.panes.count == 2 && !compare.again.isEnabled, "both show the same folder")
        let left = controller.panes[0].list, right = controller.panes[1].list
        right.onOpenFolder?(root.appending(path: "Neu"))
        try await wait { left.allItems.count == 7 && right.allItems.count == 7 && compare.again.isEnabled }
        compare.again.performClick(nil)
        try await wait { compare.result != nil && !compare.isRunning }
        #expect(compare.shown.map(\.path) == ["config/neu.json", "config/server.toml", "mods", "neu.txt"] && compare.result?.same == 5)
        #expect(compare.again.title == Cove.text("Compare Again") && !compare.toRight.isEnabled)

        // The signs in both panes.
        func mark(_ list: FolderViewController, _ name: String) -> FolderCompare.State? {
            (0..<list.outline.numberOfRows).compactMap { list.outline.view(atColumn: 0, row: $0, makeIfNecessary: true) as? FileCell }.first { $0.textField?.stringValue == name }?.mark
        }
        #expect(mark(left, "config") == .different && mark(left, "mods") == .onlyLeft && mark(left, "gleich1.txt") == nil && mark(right, "neu.txt") == .onlyRight && mark(right, "config") == .different)
        snapshot(controller.window, "compare")

        // Choosing an entry leads both panes there, and the list keeps the keyboard.
        controller.window?.makeFirstResponder(compare.table)
        compare.table.selectRowIndexes([1], byExtendingSelection: false)
        try await wait { left.root.url.lastPathComponent == "config" && right.root.url.lastPathComponent == "config" && left.selectedItems.map(\.name) == ["server.toml"] && right.selectedItems.map(\.name) == ["server.toml"] }
        #expect(controller.window?.firstResponder === compare.table && mark(right, "neu.json") == .onlyRight && mark(left, "server.toml") == .different)
        #expect(compare.again.title == Cove.text("Compare"), "the panes show other folders now")

        // Copying one across asks before it replaces, and then the list is right again.
        var asked = 0
        FileChanges.shared.answer = { _ in asked += 1; return .alertFirstButtonReturn }
        compare.table.selectRowIndexes([3], byExtendingSelection: false)
        #expect(!compare.toRight.isEnabled && compare.toLeft.isEnabled)
        compare.toLeft.performClick(nil)
        try await wait { compare.shown.map(\.path) == ["config/neu.json", "config/server.toml", "mods"] && !compare.isRunning }
        #expect(asked == 0 && (try? String(contentsOf: root.appending(path: "Alt/neu.txt"), encoding: .utf8)) == "neu")

        compare.choice.selectedSegment = 1
        _ = compare.choice.target?.perform(compare.choice.action, with: nil)
        #expect(compare.shown.map(\.path) == ["config/server.toml"])
        // Without the second pane there is nothing left to compare.
        controller.toggleTwoPanes(nil)
        #expect(compare.result == nil && controller.panes[0].list.marks.isEmpty)
    }

    @Test func comparesTwoFiles() async throws {
        defer { cleanUp(); for window in CompareWindows.shared.open { window.close() }; for editor in TextEditors.shared.open { editor.close() } }
        let lines = (1...60).map { "wert\($0) = \($0)" }
        var other = lines
        other[9] = "wert10 = 99 # geändert"
        other.remove(at: 29)
        other.insert(contentsOf: ["", "[neu]", "an = true"], at: 50)
        try write("Alt/a.toml", lines.joined(separator: "\n")); try write("Neu/a.toml", other.joined(separator: "\n"))
        let (left, right) = (root.appending(path: "Alt/a.toml"), root.appending(path: "Neu/a.toml"))
        await CompareWindows.shared.show(left, right, beside: nil)
        let window = try #require(CompareWindows.shared.open.first), table = window.table
        #expect(window.lines.changes == [9, 29, 51] && table.numberOfRows == 63 && window.window?.title == "a.toml" && table.selectedRow == 9)
        #expect(window.window?.subtitle == Cove.text("%@ differences", "3"))
        snapshot(window.window, "compare-files")
        window.step(1)
        #expect(table.selectedRow == 29)
        window.step(-1); window.step(-1)
        #expect(table.selectedRow == 51, "goes round")
        window.onlyButton.performClick(nil)
        #expect(window.rows.count { $0 == nil } == 4 && window.rows.count < 30 && window.rows[table.selectedRow] == 51)
        snapshot(window.window, "compare-only")

        // Editing goes to the same line of that file.
        window.edit(row: try #require(window.rows.firstIndex(of: 51)), isLeft: false)
        try await wait { TextEditors.shared.open.contains { $0.url == right } }
        let editor = try #require(TextEditors.shared.open.first { $0.url == right })
        try await wait { editor.editor.selectedRange().location > 0 }
        #expect((editor.editor.string as NSString).substring(from: editor.editor.selectedRange().location).hasPrefix("\n[neu]\nan = true"))

        // A file that is the same again.
        try Data(lines.joined(separator: "\n").utf8).write(to: right)
        window.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        try await wait { window.lines.changes.isEmpty }
        #expect(window.rows.count == 60 && !window.stepper.isEnabled)
    }
}
