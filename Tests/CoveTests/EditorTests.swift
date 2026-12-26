import AppKit
import Testing
@testable import Cove
@testable import CoveCore

/// The built-in text and Markdown windows.
extension AppTests.PasteTests {
    private func snapshot(_ view: NSView?, _ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["COVE_PICTURES"], let view, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: name + ".png"))
    }

    private func edit(_ editor: TextEditorController, _ new: String) {
        editor.editor.insertText(new, replacementRange: NSRange(location: 0, length: (editor.editor.string as NSString).length))
    }

    @Test func editsAndSavesText() async throws {
        defer { cleanUp(); FileChanges.shared.answer = nil }
        let url = root.appending(path: "Ziel/a.txt")
        #expect(await TextEditors.shared.show(url, beside: nil))
        let editor = try #require(TextEditors.shared.open.first { $0.url == url }), window = try #require(editor.window)
        #expect(await TextEditors.shared.show(url, beside: nil) && TextEditors.shared.open.count == 1, "one window per file")
        #expect(editor.editor.string == "alt" && !window.isDocumentEdited && editor.mode == .edit)
        edit(editor, "geändert")
        #expect(window.isDocumentEdited)
        #expect(text("Ziel/a.txt") == "alt")
        #expect(await editor.save() && !window.isDocumentEdited)
        #expect(text("Ziel/a.txt") == "geändert")
        editor.editor.undoManager?.undo()
        #expect(editor.editor.string == "alt" && window.isDocumentEdited)

        // Someone else writes too. Saving asks first, and "no" writes nothing.
        try Data("fremd!".utf8).write(to: url)
        var asked = 0
        FileChanges.shared.answer = { _ in asked += 1; return .alertFirstButtonReturn }
        #expect(await !editor.save())
        #expect(asked == 1 && text("Ziel/a.txt") == "fremd!")
        FileChanges.shared.answer = { _ in .alertSecondButtonReturn }
        #expect(await editor.save())
        #expect(text("Ziel/a.txt") == "alt")

        // Without own changes the window simply shows what is new.
        try Data("von außen".utf8).write(to: url)
        editor.lookForChanges()
        try await wait { editor.editor.string == "von außen" }

        // After a rename it saves to the new name.
        let moved = root.appending(path: "Ziel/neu.txt")
        try FileManager.default.moveItem(at: url, to: moved)
        edit(editor, "folgt")
        #expect(await editor.save())
        #expect(text("Ziel/neu.txt") == "folgt" && text("Ziel/a.txt") == nil)

        // Closing with changes asks. Cancel stays, "Don't Save" closes and leaves the file alone.
        edit(editor, "verworfen")
        FileChanges.shared.answer = { _ in .alertSecondButtonReturn }
        #expect(await !TextEditors.shared.closeAll())
        FileChanges.shared.answer = { _ in .alertThirdButtonReturn }
        #expect(!editor.windowShouldClose(window))
        try await wait { TextEditors.shared.open.isEmpty }
        #expect(text("Ziel/neu.txt") == "folgt")
        #expect(await !TextEditors.shared.show(root.appending(path: "gibt es nicht"), beside: nil))
    }

    @Test func markdownReadsAndEdits() async throws {
        defer { cleanUp() }
        let source = "# Titel\n\nEin **fetter** Text mit `Code`, einem [Link](https://example.com) und [Datei](a.txt).\n\n- [ ] offen\n- [x] erledigt\n  1. darin\n- weiter\n\n> Ein Zitat\n\n```swift\nlet a = 1\nlet b = 2\n```\n\n| Name | Zahl |\n|---|--:|\n| eins | 1 |\n| zwei | 2 |\n\n---\n\nEnde ![Bild](https://example.com/b.png)\n"
        let url = root.appending(path: "Ziel/Lies mich.md")
        try Data(source.utf8).write(to: url)
        #expect(TextEditors.wants(url, text: false, markdown: true) && !TextEditors.wants(url, text: true, markdown: false))
        #expect(await TextEditors.shared.show(url, beside: nil))
        let editor = try #require(TextEditors.shared.open.first { $0.url == url })
        defer { editor.close() }
        #expect(editor.mode == .read)
        try await wait { editor.reader.string.contains("Titel") }
        let shown = editor.reader.string
        #expect(shown.contains("☐\toffen") && shown.contains("☑\terledigt") && shown.contains("1.\tdarin") && shown.contains("•\tweiter"))
        #expect(!shown.contains("**") && !shown.contains("```") && !shown.contains("|"))
        let storage = try #require(editor.reader.textStorage)
        #expect((storage.attribute(.link, at: (shown as NSString).range(of: "Datei").location, effectiveRange: nil) as? URL)?.path == root.appending(path: "Ziel/a.txt").path)
        editor.window?.contentView?.layoutSubtreeIfNeeded()
        snapshot(editor.window?.contentView, "markdown")
        editor.mode = .both
        edit(editor, "## Neu\n\n" + source)
        try await wait { editor.reader.string.hasPrefix("Neu") }
        editor.window?.contentView?.layoutSubtreeIfNeeded()
        snapshot(editor.window?.contentView, "markdown-both")
        #expect(text("Ziel/Lies mich.md") == source, "nothing is written before saving")
    }

    @Test func doubleClickFollowsTheSettings() async throws {
        defer { cleanUp(); UserDefaults.standard.removeObject(forKey: Settings.textEditor) }
        let list = controller.panes[0].list
        try await wait { list.allItems.count == 2 }
        list.open([try #require(list.root.children?.first)], inTabs: false)
        try await wait { TextEditors.shared.open.count == 1 }
        TextEditors.shared.open.first?.close()
        #expect(TextEditors.shared.open.isEmpty)
    }
}
