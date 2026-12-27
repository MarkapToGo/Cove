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
        #expect(TextEditors.wants(url, text: false, markdown: true, tables: true) && !TextEditors.wants(url, text: true, markdown: false, tables: true))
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

    /// A CSV file from the double-click to the saved cell.
    @Test func showsAndEditsTables() async throws {
        defer { cleanUp(); FileChanges.shared.answer = nil; for key in ["TableEditor"] { UserDefaults.standard.removeObject(forKey: key) } }
        let url = root.appending(path: "Ziel/Rechnungen.csv")
        let start = "Kunde;Betrag;Bezahlt am;Notiz\r\nMüller, Anna;1.234,50 €;24.12.2026;\"sagt \"\"danke\"\"\"\r\nBäcker;99,00 €;02.01.2027;\r\nZoo;7,25 €;15.06.2025;\"zwei\r\nZeilen\"\r\n"
        try Data(start.utf8).write(to: url)
        func saved() -> String { (try? String(decoding: Data(contentsOf: url), as: UTF8.self)) ?? "" }
        #expect(TextEditors.wants(url, text: false, markdown: false, tables: true) && !TextEditors.wants(url, text: true, markdown: true, tables: false))
        #expect(await TextEditors.shared.show(url, beside: nil))
        let editor = try #require(TextEditors.shared.open.first { $0.url == url }), sheet = try #require(editor.sheet), window = try #require(editor.window)
        try await wait { sheet.rows.count == 3 }
        #expect(editor.mode == .read && !window.isDocumentEdited && sheet.rows == [1, 2, 3] && sheet.columns == 4)
        #expect(sheet.view.tableColumns.map(\.title) == ["", "Kunde", "Betrag", "Bezahlt am", "Notiz"])
        #expect(window.subtitle.contains("3") && window.subtitle.contains("4"))
        func shown(_ row: Int, _ column: Int) -> String { (sheet.view.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue ?? "–" }
        #expect(shown(0, 0) == "1" && shown(0, 1) == "Müller, Anna" && shown(0, 4) == "sagt \"danke\"" && shown(2, 4) == "zwei ⏎ Zeilen")
        window.contentView?.layoutSubtreeIfNeeded()
        snapshot(window.contentView?.superview, "table")

        // Sorted by amount and by date: only on screen.
        let amount = sheet.view.tableColumns[2], date = sheet.view.tableColumns[3]
        sheet.tableView(sheet.view, didClick: amount)
        try await wait { sheet.rows == [3, 2, 1] }
        sheet.tableView(sheet.view, didClick: amount)
        try await wait { sheet.rows == [1, 2, 3] }
        sheet.tableView(sheet.view, didClick: date)
        try await wait { sheet.rows == [3, 1, 2] }
        #expect(!window.isDocumentEdited)

        // The first cell on screen is in the last row of the file.
        func type(_ new: String, _ row: Int, _ column: Int) throws {
            sheet.edit(row, column)
            let typing = try #require(window.firstResponder as? NSTextView)
            typing.selectAll(nil)
            typing.insertText(new, replacementRange: typing.selectedRange())
        }
        try type("Tierpark; Nord", 0, 0)
        sheet.endEditing()
        #expect(window.isDocumentEdited && sheet.rows == [3, 1, 2] && shown(0, 1) == "Tierpark; Nord")
        // Saving also takes a cell that is still being edited.
        try type("100,00 €", 2, 1)
        #expect(await editor.save())
        let wanted = start.replacingOccurrences(of: "Zoo", with: "\"Tierpark; Nord\"").replacingOccurrences(of: "99,00", with: "100,00")
        #expect(saved() == wanted, "nothing else has changed")

        // Undo works from the table. Escape changes nothing.
        let undo = NSMenuItem(title: "", action: #selector(CellsView.undo(_:)), keyEquivalent: "")
        #expect(window.firstResponder === sheet.view && sheet.view.validateUserInterfaceItem(undo))
        sheet.view.undo(nil)
        try await wait { shown(2, 2) == "99,00 €" }
        sheet.view.redo(nil)
        try await wait { shown(2, 2) == "100,00 €" }
        try type("falsch", 1, 0)
        (window.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(shown(1, 1) == "Müller, Anna" && !window.isDocumentEdited)

        // Tab goes on to the next cell.
        try type("Anna", 1, 0)
        (window.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.insertTab(_:)))
        try await wait { (window.firstResponder as? NSTextView)?.string == "1.234,50 €" }
        sheet.endEditing()
        #expect(shown(1, 1) == "Anna")

        // Searching, copying, new and deleted rows.
        sheet.search = "TIERPARK"
        try await wait { sheet.rows == [3] }
        snapshot(window.contentView?.superview, "table-search")
        sheet.view.selectRowIndexes([0], byExtendingSelection: false)
        sheet.view.copy(nil)
        #expect(NSPasteboard.forFiles.string(forType: .string) == "Tierpark; Nord\t7,25 €\t15.06.2025\t\"zwei\nZeilen\"")
        sheet.search = ""
        try await wait { sheet.rows == [3, 1, 2] }
        sheet.view.selectRowIndexes([1], byExtendingSelection: false)
        sheet.addRow(nil)
        #expect(sheet.rows == [4, 1, 2, 3] && sheet.table.value(2, 0) == "" && sheet.table.count == 5)
        sheet.endEditing()
        sheet.view.selectRowIndexes([1, 2], byExtendingSelection: false)
        sheet.deleteRows(nil)
        try await wait { sheet.rows == [2, 1] || sheet.rows == [1, 2] }
        #expect(await editor.save())
        #expect(saved() == "Kunde;Betrag;Bezahlt am;Notiz\r\nBäcker;100,00 €;02.01.2027;\r\n\"Tierpark; Nord\";7,25 €;15.06.2025;\"zwei\r\nZeilen\"\r\n")

        // As text beside it, and what is typed there shows in the table.
        editor.mode = .both
        edit(editor, "a,b\n1,2\n3,4\n5,6")
        try await wait { sheet.rows.count == 3 && sheet.columns == 2 }
        snapshot(window.contentView?.superview, "table-both")
        sheet.changeTitles(nil)
        #expect(sheet.rows.count == 4 && sheet.view.tableColumns.map(\.title) == ["", "A", "B"])
        FileChanges.shared.answer = { _ in .alertThirdButtonReturn }
        #expect(await TextEditors.shared.closeAll())
        editor.close()
        #expect(TableSide.letters(0) == "A" && TableSide.letters(25) == "Z" && TableSide.letters(26) == "AA" && TableSide.letters(701) == "ZZ" && TableSide.letters(702) == "AAA")
    }

    /// Big ones too, up to the size limit for text.
    @Test func largeTablesAreQuick() async throws {
        defer { cleanUp() }
        let url = root.appending(path: "Ziel/groß.csv")
        try Data(("Name,Betrag,Ort\n" + (0..<200_000).map { "Kunde \($0),\($0 % 977).5,\"Ort \($0 % 31)\"\n" }.joined()).utf8).write(to: url)
        let clock = ContinuousClock(), start = clock.now
        #expect(await TextEditors.shared.show(url, beside: nil))
        let editor = try #require(TextEditors.shared.open.first { $0.url == url }), sheet = try #require(editor.sheet)
        try await wait { sheet.rows.count == 200_000 }
        let opened = clock.now - start
        let changing = clock.measure { sheet.edit(150_000, 0); (editor.window?.firstResponder as? NSTextView)?.insertText("neu", replacementRange: NSRange(location: 0, length: 0)); sheet.endEditing() }
        #expect(sheet.table.value(150_001, 0).hasPrefix("neu"))
        print("TIMES opened \(opened), changed a cell \(changing)")
        #expect(opened < .seconds(10) && changing < .seconds(5))
        editor.close()
    }
}
