import AppKit
import SQLite3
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

    private func wants(_ url: URL, without key: String) -> Bool {
        UserDefaults.standard.set(false, forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        return OwnWindows.wants(url)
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

    /// Signs that only look the same are a change too, and pasting or deleting a word leaves the spaces around it alone.
    @Test func keepsExactlyWhatWasTyped() async throws {
        defer { cleanUp() }
        let url = root.appending(path: "genau.yaml"), old = "name: fu\u{308}r\n  key: my_ x\n"
        try Data(old.utf8).write(to: url)
        #expect(await TextEditors.shared.show(url, beside: nil))
        let editor = try #require(TextEditors.shared.open.first { $0.url == url })
        editor.editor.insertText("\u{fc}", replacementRange: (editor.editor.string as NSString).range(of: "u\u{308}", options: .literal))
        #expect(editor.hasChanges)
        #expect(await editor.save())
        let saved = try Data(contentsOf: url)
        #expect(saved == Data("name: f\u{fc}r\n  key: my_ x\n".utf8))

        let view = editor.editor, board = NSPasteboard(name: .init("cove-tests-word"))
        defer { board.releaseGlobally(); editor.window?.close() }
        board.clearContents()
        view.setSelectedRange((view.string as NSString).range(of: "key"))
        view.selectWord(nil)
        #expect(view.writeSelection(to: board, types: view.writablePasteboardTypes))
        view.setSelectedRange(NSRange(location: NSMaxRange((view.string as NSString).range(of: "my_")), length: 0))
        #expect(view.readSelection(from: board) && view.string.contains("  key: my_key x"))
    }

    /// Typing on after changing one's mind about quitting, saving twice, and undo after a change from outside.
    @Test func textsStaySafe() async throws {
        defer { cleanUp(); FileChanges.shared.answer = nil }
        let one = root.appending(path: "Ziel/a.txt"), two = root.appending(path: "Ziel/zwei.txt")
        try Data("zwei".utf8).write(to: two)
        #expect(await TextEditors.shared.show(one, beside: nil))
        #expect(await TextEditors.shared.show(two, beside: nil))
        let first = try #require(TextEditors.shared.open.first { $0.url == one }), second = try #require(TextEditors.shared.open.first { $0.url == two })
        edit(first, "eins neu"); edit(second, "zwei neu")
        var asked = 0
        FileChanges.shared.answer = { _ in asked += 1; return asked == 1 ? .alertThirdButtonReturn : .alertSecondButtonReturn }
        #expect(await !TextEditors.shared.closeAll())
        #expect(asked == 2 && first.hasChanges && first.window?.isDocumentEdited == true, "what was given up counts again")
        #expect(await first.save())
        #expect(text("Ziel/a.txt") == "eins neu")

        // The second save waits for the first one and has nothing left to do.
        asked = 0
        edit(first, "eins ganz neu")
        let saves = [Task { await first.save() }, Task { await first.save() }]
        for save in saves { #expect(await save.value) }
        #expect(asked == 0 && text("Ziel/a.txt") == "eins ganz neu")

        try Data("von außen und länger".utf8).write(to: one)
        first.lookForChanges()
        try await wait { first.editor.string == "von außen und länger" }
        #expect(first.editor.undoManager?.canUndo == false)
        first.editor.undoManager?.undo()
        #expect(first.editor.string == "von außen und länger")
        edit(first, "danach")
        first.editor.undoManager?.undo()
        #expect(first.editor.string == "von außen und länger", "new steps can be undone")
        FileChanges.shared.answer = { _ in .alertThirdButtonReturn }
        for editor in [first, second] { editor.close() }
        #expect(TextEditors.shared.open.isEmpty)
    }

    @Test func markdownReadsAndEdits() async throws {
        UserDefaults.standard.set(true, forKey: Settings.startsReading)
        defer { UserDefaults.standard.removeObject(forKey: Settings.startsReading) }
        defer { cleanUp() }
        let source = "# Titel\n\nEin **fetter** Text mit `Code`, einem [Link](https://example.com) und [Datei](a.txt).\n\n- [ ] offen\n- [x] erledigt\n  1. darin\n- weiter\n\n> Ein Zitat\n\n```swift\nlet a = 1\nlet b = 2\n```\n\n| Name | Zahl |\n|---|--:|\n| eins | 1 |\n| zwei | 2 |\n\n---\n\nEnde ![Bild](https://example.com/b.png)\n"
        let url = root.appending(path: "Ziel/Lies mich.md")
        try Data(source.utf8).write(to: url)
        #expect(wants(url, without: Settings.textEditor) && !wants(url, without: Settings.markdown))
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
        UserDefaults.standard.set(true, forKey: Settings.startsReading)
        defer { UserDefaults.standard.removeObject(forKey: Settings.startsReading) }
        defer { cleanUp(); FileChanges.shared.answer = nil; for key in ["TableEditor"] { UserDefaults.standard.removeObject(forKey: key) } }
        let url = root.appending(path: "Ziel/Rechnungen.csv")
        let start = "Kunde;Betrag;Bezahlt am;Notiz\r\nMüller, Anna;1.234,50 €;24.12.2026;\"sagt \"\"danke\"\"\"\r\nBäcker;99,00 €;02.01.2027;\r\nZoo;7,25 €;15.06.2025;\"zwei\r\nZeilen\"\r\n"
        try Data(start.utf8).write(to: url)
        func saved() -> String { (try? String(decoding: Data(contentsOf: url), as: UTF8.self)) ?? "" }
        #expect(wants(url, without: Settings.textEditor) && !wants(url, without: Settings.tables))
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
        // While the rows are still being sorted, a new one would push another out of the list.
        sheet.addRow(nil)
        #expect(sheet.table.count == 4)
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

    /// What is being typed ends up in its own cell, whatever happens to the rows or the file meanwhile.
    @Test func typingInACellSurvivesOtherChanges() async throws {
        UserDefaults.standard.set(true, forKey: Settings.startsReading)
        defer { UserDefaults.standard.removeObject(forKey: Settings.startsReading) }
        defer { cleanUp(); FileChanges.shared.answer = nil }
        let url = root.appending(path: "Ziel/liste.csv"), start = "Name,Ort\nAnna,Bonn\nBert,Köln\nCara,Mainz\nDora,Trier\n"
        try Data(start.utf8).write(to: url)
        #expect(await TextEditors.shared.show(url, beside: nil))
        let editor = try #require(TextEditors.shared.open.first { $0.url == url }), sheet = try #require(editor.sheet), window = try #require(editor.window)
        try await wait { sheet.rows.count == 4 }
        func type(_ new: String, _ row: Int, _ column: Int) throws {
            sheet.edit(row, column)
            let typing = try #require(window.firstResponder as? NSTextView)
            typing.selectAll(nil)
            typing.insertText(new, replacementRange: typing.selectedRange())
        }
        /// As by a right-click on another row: the row being typed in is not the one that is meant.
        func delete(_ row: Int) { sheet.view.selectRowIndexes([row], byExtendingSelection: false); sheet.deleteRows(nil) }
        try type("Dorothea", 3, 0)
        delete(0)
        #expect(editor.editor.string == "Name,Ort\nBert,Köln\nCara,Mainz\nDorothea,Trier\n")
        try await wait { sheet.rows == [1, 2, 3] }
        try type("Caroline", 1, 0)
        sheet.view.selectRowIndexes([0], byExtendingSelection: false)
        sheet.addRow(nil)
        sheet.endEditing()
        #expect(editor.editor.string == "Name,Ort\nBert,Köln\n,\nCaroline,Mainz\nDorothea,Trier\n" && sheet.table.value(3, 0) == "Caroline")
        try type("Berta", 0, 0)
        sheet.changeTitles(nil)
        #expect(sheet.table.value(1, 0) == "Berta" && editor.editor.string.contains("Berta,Köln"))
        #expect(await editor.save())

        // Another program writes while a cell is open. The typed value is a change like any other, so the file is not taken over.
        try type("Emil", 0, 0)
        try Data("Neu,Oben\nName,Ort\nBerta,Köln\n".utf8).write(to: url)
        editor.lookForChanges()
        try await wait { window.isDocumentEdited }
        try await Task.sleep(for: .milliseconds(200))
        #expect(editor.editor.string == "Emil,Ort\nBerta,Köln\n,\nCaroline,Mainz\nDorothea,Trier\n")
        // With nothing typed, the new file is shown.
        edit(editor, "Name" + editor.editor.string.dropFirst(4))
        try await wait { !window.isDocumentEdited }
        sheet.edit(0, 0)
        editor.lookForChanges()
        try await wait { sheet.table.count == 3 && editor.editor.string.hasPrefix("Neu,Oben") }

        // The text changes under an open cell: the value goes to its own place in the new text, or nowhere.
        editor.mode = .both
        try await wait { sheet.view.numberOfRows == sheet.rows.count }
        try type("Bernd", sheet.rows.count - 1, 0)
        editor.editor.insertText("x,y\n", replacementRange: NSRange(location: 0, length: 0))
        await sheet.read(editor.editor.string)
        sheet.endEditing()
        #expect(["x,y\nNeu,Oben\nName,Ort\nBerta,Köln\n", "x,y\nNeu,Oben\nName,Ort\nBernd,Köln\n"].contains(editor.editor.string))
        #expect((0..<sheet.table.count).map { sheet.table.value($0, 1) } == ["y", "Oben", "Ort", "Köln"])
        FileChanges.shared.answer = { _ in .alertThirdButtonReturn }
        #expect(await TextEditors.shared.closeAll())
        editor.close()
    }

    /// Clearing the only cell of the last row keeps the row, and rows are only taken out of the table that is on screen.
    @Test func rowsStayTheOnesOnScreen() async throws {
        UserDefaults.standard.set(true, forKey: Settings.startsReading)
        defer { UserDefaults.standard.removeObject(forKey: Settings.startsReading) }
        defer { cleanUp(); FileChanges.shared.answer = nil }
        FileChanges.shared.answer = { _ in .alertThirdButtonReturn }
        func open(_ name: String, _ content: String) async throws -> (TextEditorController, TableSide) {
            let url = root.appending(path: "Ziel/" + name)
            try Data(content.utf8).write(to: url)
            #expect(await TextEditors.shared.show(url, beside: nil))
            let editor = try #require(TextEditors.shared.open.first { $0.url == url }), sheet = try #require(editor.sheet)
            try await wait { sheet.table.count == content.split(separator: "\n").count }
            return (editor, sheet)
        }
        let (one, only) = try await open("eins.csv", "a\nb")
        only.edit(only.rows.count - 1, 0)
        let typing = try #require(one.window?.firstResponder as? NSTextView)
        typing.selectAll(nil)
        typing.insertText("", replacementRange: typing.selectedRange())
        only.endEditing()
        #expect(one.editor.string == "a\n\"\"" && only.table.count == 2)

        // A cell without its last quote takes the rest of the file. The new row still is one of its own.
        let (torn, cells) = try await open("offen.csv", "a,b\n1,\"offen")
        cells.view.selectRowIndexes([cells.rows.count - 1], byExtendingSelection: false)
        cells.addRow(nil)
        #expect(torn.editor.string == "a,b\n1,\"offen\"\n," && cells.table.count == 3)

        let (two, sheet) = try await open("zwei.csv", "N,O\na,1\nb,2\nc,3\n")
        two.mode = .both
        two.editor.insertText("x,9\n", replacementRange: NSRange(location: 4, length: 0))
        sheet.view.selectRowIndexes([1], byExtendingSelection: false)
        sheet.deleteRows(nil)
        sheet.addRow(nil)
        #expect(two.editor.string == "N,O\nx,9\na,1\nb,2\nc,3\n", "the table does not know the new text yet")
        try await wait { sheet.rows.count == 4 }
        sheet.view.selectRowIndexes([2], byExtendingSelection: false)
        sheet.deleteRows(nil)
        #expect(two.editor.string == "N,O\nx,9\na,1\nc,3\n")
        #expect(await TextEditors.shared.closeAll())
        for editor in [one, two] { editor.close() }
    }

    /// Big ones too, up to the size limit for text.
    @Test func largeTablesAreQuick() async throws {
        UserDefaults.standard.set(true, forKey: Settings.startsReading)
        defer { UserDefaults.standard.removeObject(forKey: Settings.startsReading) }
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
        // Until the new order is found, no row may lead past the end of a table that got shorter.
        sheet.search = "Kunde 19"
        try await wait { sheet.rows.count < 200_000 }
        sheet.show(TableText("Name,Betrag,Ort\nKunde 1,2,x\nZoo,3,y\n"))
        #expect(sheet.rows.allSatisfy { $0 < 3 } && sheet.view.numberOfRows == sheet.rows.count)
        try await wait { sheet.rows.isEmpty }
        editor.close()
    }

    /// Settings files as a tree: fold, search, change a value, and what happens with broken ones.
    @Test func showsAndEditsTrees() async throws {
        UserDefaults.standard.set(true, forKey: Settings.startsReading)
        defer { UserDefaults.standard.removeObject(forKey: Settings.startsReading) }
        defer { cleanUp(); FileChanges.shared.answer = nil }
        let url = root.appending(path: "Ziel/quest.snbt")
        let start = "{\n\t# keep me\n\tid: \"0A1B\"\n\ttitle: \"Erste Schritte\"\n\ttasks: [{\n\t\tcount: 16L\n\t\titem: \"minecraft:stone\"\n\t}]\n\toptional: false\n}\n"
        try Data(start.utf8).write(to: url)
        func saved() -> String { (try? String(decoding: Data(contentsOf: url), as: UTF8.self)) ?? "" }
        #expect(wants(url, without: Settings.textEditor) && OwnWindows.wants(url) && OwnWindows.kind(of: url) == .text)
        #expect(await OwnWindows.show(url, beside: nil))
        let editor = try #require(TextEditors.shared.open.first { $0.url == url }), tree = try #require(editor.tree), window = try #require(editor.window)
        try await wait { tree.view.numberOfRows == 7 }
        func shown(_ row: Int, _ column: Int) -> String { (tree.view.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue ?? "–" }
        #expect(editor.mode == .read && shown(0, 0) == "id" && shown(0, 1) == "0A1B" && shown(4, 0) == "count" && shown(4, 1) == "16L" && shown(3, 0) == "1")
        #expect(window.subtitle.contains("7") && !window.isDocumentEdited)
        window.contentView?.layoutSubtreeIfNeeded()
        snapshot(window.contentView?.superview, "tree")
        #expect(tree.address(try #require(tree.view.item(atRow: 4) as? TreeItem)) == "tasks[0].count")

        func type(_ new: String, _ row: Int) throws {
            tree.edit(row)
            let typing = try #require(window.firstResponder as? NSTextView)
            typing.selectAll(nil)
            typing.insertText(new, replacementRange: typing.selectedRange())
        }
        // A number stays a number, and words don't fit there.
        try type("many", 4)
        tree.endEditing()
        #expect(shown(4, 1) == "16L" && !window.isDocumentEdited)
        try type("32", 4)
        tree.endEditing()
        try type("Los \"geht's\"", 1)
        #expect(await editor.save())
        #expect(saved() == start.replacingOccurrences(of: "16L", with: "32L").replacingOccurrences(of: "Erste Schritte", with: "Los \\\"geht's\\\""), "nothing else has changed")
        tree.view.undo(nil)
        try await wait { shown(1, 1) == "Erste Schritte" }

        // Searching shows what was found with everything it is in, and afterwards all is as before.
        tree.view.collapseItem(tree.view.item(atRow: 2))
        try await wait { tree.view.numberOfRows == 4 }
        tree.search = "STONE"
        try await wait { tree.view.numberOfRows == 3 }
        #expect(tree.found == 1 && shown(2, 1) == "minecraft:stone")
        tree.search = ""
        try await wait { tree.view.numberOfRows == 4 }
        tree.openAll(nil)
        #expect(tree.view.numberOfRows == 7)
        tree.closeAll(nil)
        #expect(tree.view.numberOfRows == 4)

        // Another program writes while a value is being typed: that counts as a change, and nothing gets mixed up.
        #expect(await editor.save())
        let before = editor.editor.string
        try type("Andere", 1)
        try Data(("{\n\tneu: 1" + before.dropFirst()).utf8).write(to: url)
        editor.lookForChanges()
        try await wait { window.isDocumentEdited }
        try await Task.sleep(for: .milliseconds(200))
        #expect(editor.editor.string == before.replacingOccurrences(of: "Erste Schritte", with: "Andere"))

        // Broken while typing: the line is told, and the tree stays as it was.
        editor.mode = .both
        edit(editor, "{\n a: 1\n b\n}")
        try await wait { tree.badLine == 4 || tree.badLine == 3 }
        #expect(tree.view.numberOfRows == 4 && window.subtitle.contains(String(tree.badLine ?? 0)))
        edit(editor, "{ a: 1, b: { c: 2 } }")
        try await wait { tree.badLine == nil && tree.view.numberOfRows == 2 }
        FileChanges.shared.answer = { _ in .alertThirdButtonReturn }
        #expect(await TextEditors.shared.closeAll())
        editor.close()
    }

    /// Broken files open as text, binary ones only to look at, and without the setting everything is as before.
    @Test func treesOfOtherFiles() async throws {
        UserDefaults.standard.set(true, forKey: Settings.startsReading)
        defer { UserDefaults.standard.removeObject(forKey: Settings.startsReading) }
        defer { cleanUp(); UserDefaults.standard.removeObject(forKey: Settings.trees) }
        func open(_ name: String, _ data: Data) async throws -> TextEditorController {
            let url = root.appending(path: "Ziel/" + name)
            try data.write(to: url)
            #expect(await OwnWindows.show(url, beside: nil))
            return try #require(TextEditors.shared.open.first { $0.url == url })
        }
        let broken = try await open("kaputt.json", Data("{\n\"a\": 1,\n\"b\" 2\n}".utf8))
        try await wait { broken.mode == .edit }
        #expect(broken.window?.subtitle.contains("3") == true)
        broken.close()

        let list = try PropertyListSerialization.data(fromPropertyList: ["Name": "Cove", "On": true, "Many": [1, 2.5]] as [String: Any], format: .binary, options: 0)
        let binary = try await open("binär.plist", list), tree = try #require(binary.tree)
        try await wait { tree.view.numberOfRows == 5 }
        #expect(binary.isFixed && !binary.editor.isEditable && !binary.hasChanges && binary.window?.subtitle.contains(Cove.text("view only")) == true)
        tree.edit(1)
        #expect(!(binary.window?.firstResponder is NSTextView))
        snapshot(binary.window?.contentView?.superview, "tree-plist")
        binary.close()

        // A value that would break the file is not taken, and the entry is still there afterwards.
        let start = "a = 1\nday = 1979-05-27\n", dated = try await open("tag.toml", Data(start.utf8)), dates = try #require(dated.tree)
        try await wait { dates.view.numberOfRows == 2 }
        dates.edit(1)
        let typing = try #require(dated.window?.firstResponder as? NSTextView)
        typing.selectAll(nil)
        typing.insertText("T1", replacementRange: typing.selectedRange())
        dates.endEditing()
        #expect(dated.editor.string == start && dates.badLine == nil && dates.view.numberOfRows == 2)
        dated.close()

        UserDefaults.standard.set(false, forKey: Settings.trees)
        let plain = try await open("plain.json", Data("{\"a\": 1}".utf8))
        #expect(plain.mode == .edit && OwnWindows.wants(plain.url))
        #expect(plain.tree == nil)
        plain.close()
        UserDefaults.standard.set(false, forKey: Settings.textEditor)
        #expect(!OwnWindows.wants(plain.url) && OwnWindows.kind(of: plain.url) == .text)
        UserDefaults.standard.removeObject(forKey: Settings.textEditor)
    }

    /// A database: its tables, sorting, searching and copying. The file is never written to.
    @Test func showsDatabases() async throws {
        defer { cleanUp() }
        let url = root.appending(path: "Ziel/kunden.db")
        var handle: OpaquePointer?
        sqlite3_open(url.path(percentEncoded: false), &handle)
        sqlite3_exec(handle, "CREATE TABLE Kunden(id INTEGER PRIMARY KEY, Name TEXT, Umsatz REAL, Bild BLOB); INSERT INTO Kunden VALUES (1,'Müller, Anna',1234.5,x'00FF'),(2,'Bäcker',99,NULL),(3,'Zoo',NULL,NULL); CREATE TABLE Zahlen(n); WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM c WHERE i<5000) INSERT INTO Zahlen SELECT i FROM c; CREATE TABLE leer(x); CREATE VIEW Große AS SELECT Name FROM Kunden WHERE Umsatz>1000;", nil, nil, nil)
        sqlite3_close(handle)
        let before = try Data(contentsOf: url)
        #expect(OwnWindows.kind(of: url) == .database && !wants(url, without: Settings.databases) && OwnWindows.wants(url))
        #expect(await OwnWindows.show(url, beside: nil))
        let shown = try #require(DatabaseWindows.shared.open.first), window = try #require(shown.window)
        defer { shown.close() }
        #expect(await OwnWindows.show(url, beside: nil) && DatabaseWindows.shared.open.count == 1)
        func cell(_ row: Int, _ column: Int) -> String { (shown.view.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue ?? "–" }
        try await wait { shown.count == 3 && shown.view.tableColumns.count == 4 }
        #expect(shown.names.numberOfRows == 4 && shown.view.tableColumns.map(\.title) == ["id", "Name", "Umsatz", "Bild"])
        #expect(cell(0, 1) == "Müller, Anna" && cell(0, 2) == "1234.5" && cell(1, 3) == "–" && cell(0, 3).contains("2"))
        window.layoutIfNeeded()
        snapshot(window.contentView?.superview, "database")
        snapshot(shown.names, "database-names")
        let first = shown.names.convert(shown.names.rect(ofRow: 0), to: nil), last = shown.names.convert(shown.names.rect(ofRow: 3), to: nil)
        #expect(first.maxY <= window.contentLayoutRect.maxY && last.minY > 0 && first.width > 150, "below the title bar and in sight")
        #expect((shown.names.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue == "Kunden")

        shown.tableView(shown.view, didClick: shown.view.tableColumns[2])
        try await wait { cell(0, 1) == "Bäcker" }
        #expect(cell(2, 1) == "Zoo", "nothing comes last")
        shown.search("anna")
        try await wait { shown.count == 1 && cell(0, 1) == "Müller, Anna" }
        #expect(window.subtitle.contains("3"))
        shown.view.selectRowIndexes([0], byExtendingSelection: false)
        shown.copyRows(nil)
        try await wait { NSPasteboard.forFiles.string(forType: .string)?.hasPrefix("1\tMüller, Anna\t1234.5\t") == true }
        shown.search("gibt es nicht")
        try await wait { shown.count == 0 }

        // Far down in a longer table: rows are read when they come into view.
        let numbers = try #require(shown.tables.firstIndex { $0.name == "Zahlen" })
        shown.names.selectRowIndexes([numbers], byExtendingSelection: false)
        try await wait { shown.count == 5000 && shown.view.tableColumns.count == 1 }
        _ = cell(4999, 0)
        try await wait { cell(4999, 0) == "5000" }
        // Scrolling on while a search that finds little is still running.
        shown.search("4999")
        _ = cell(4500, 0)
        try await wait { shown.count == 1 && cell(0, 0) == "4999" }
        shown.search("")
        try await wait { shown.count == 5000 }
        // Searching at once, before the first rows of another table are there.
        let people = try #require(shown.tables.firstIndex { $0.name == "Kunden" })
        shown.names.selectRowIndexes([people], byExtendingSelection: false)
        shown.search("Zoo")
        try await wait { shown.count == 1 && cell(0, 1) == "Zoo" }
        #expect(shown.view.tableColumns.map(\.title) == ["id", "Name", "Umsatz", "Bild"] && shown.all == 3)
        shown.names.selectRowIndexes([numbers], byExtendingSelection: false)
        try await wait { shown.count == 5000 }
        #expect(try Data(contentsOf: url) == before)

        // Another program adds a table.
        sqlite3_open(url.path(percentEncoded: false), &handle)
        sqlite3_exec(handle, "CREATE TABLE neu(x); INSERT INTO Zahlen VALUES (0);", nil, nil, nil)
        sqlite3_close(handle)
        shown.lookForChanges()
        try await wait { shown.names.numberOfRows == 5 && shown.count == 5001 }

        // Another program takes away the table on show, and a different one takes its place in the list.
        shown.names.selectRowIndexes([people], byExtendingSelection: false)
        try await wait { shown.view.tableColumns.count == 4 }
        sqlite3_open(url.path(percentEncoded: false), &handle)
        sqlite3_exec(handle, "DROP VIEW Große; DROP TABLE Kunden;", nil, nil, nil)
        sqlite3_close(handle)
        shown.lookForChanges()
        try await wait { shown.names.numberOfRows == 3 && shown.view.tableColumns.count == 1 }
        #expect(shown.look?.table == shown.tables[shown.names.selectedRow].name)
        sqlite3_open(url.path(percentEncoded: false), &handle)
        sqlite3_exec(handle, "DROP TABLE Zahlen; DROP TABLE leer; DROP TABLE neu;", nil, nil, nil)
        sqlite3_close(handle)
        shown.lookForChanges()
        try await wait { shown.names.numberOfRows == 0 && shown.look == nil }
        #expect(shown.count == 0 && shown.view.tableColumns.isEmpty)

        let fake = root.appending(path: "Ziel/Thumbs.db")
        try Data("nichts".utf8).write(to: fake)
        #expect(OwnWindows.kind(of: fake) != .database)
    }

    /// A font: preview, and installing into a folder of the test.
    @Test func showsAndInstallsFonts() async throws {
        let usual = FontWindows.folder
        defer { cleanUp(); FontWindows.folder = usual }
        FontWindows.folder = root.appending(path: "Schriften", directoryHint: .isDirectory)
        let source = URL(filePath: "/System/Library/Fonts/Helvetica.ttc"), url = root.appending(path: "Ziel/Meine.ttc")
        try FileManager.default.copyItem(at: source, to: url)
        #expect(OwnWindows.kind(of: url) == .font && OwnWindows.wants(url) && !wants(url, without: Settings.fonts))
        #expect(await OwnWindows.show(url, beside: nil))
        let shown = try #require(FontWindows.shared.open.first), window = try #require(shown.window)
        defer { shown.close() }
        #expect(shown.sheet.string.contains("ABCDEFG") && shown.sheet.string.contains("ÄÖÜ") && window.subtitle.contains("Helvetica"))
        window.layoutIfNeeded()
        snapshot(window.contentView?.superview, "font")
        shown.choose(1)
        #expect(window.subtitle.contains("Bold") || window.subtitle != "Helvetica")
        shown.sample.stringValue = "Käse 漢"
        shown.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: shown.sample))
        #expect(shown.sheet.string.contains("Käse") && !shown.sheet.string.contains("漢"), "only signs of this font")

        // Helvetica is there already, so there is nothing to install. The copying itself still works.
        #expect(shown.isInstalled && !shown.install.isEnabled)
        await shown.installNow()
        #expect(FileManager.default.fileExists(atPath: FontWindows.folder.appending(path: "Meine.ttc").path) && FileManager.default.fileExists(atPath: url.path))
        #expect(FontWindowController.signs(CharacterSet(charactersIn: "b a\u{301}😀")) == ["a", "b", "😀"])

        let fake = root.appending(path: "Ziel/kaputt.ttf")
        try Data("nichts".utf8).write(to: fake)
        #expect(await !OwnWindows.show(fake, beside: nil))
    }

    /// Every file opens as text to edit, and searching stays there. The scale is the same in all windows.
    @Test func startsWithTextAndScales() async throws {
        defer { cleanUp(); UserDefaults.standard.removeObject(forKey: "EditorTextSize") }
        UserDefaults.standard.removeObject(forKey: "EditorTextSize")
        func open(_ name: String, _ content: String) async throws -> TextEditorController {
            let url = root.appending(path: "Ziel/" + name)
            try Data(content.utf8).write(to: url)
            #expect(await OwnWindows.show(url, beside: nil))
            return try #require(TextEditors.shared.open.first { $0.url == url })
        }
        let pack = try await open("pack.mcmeta", "{\"pack\": {\"pack_format\": 15, \"description\": \"Größe größe\"}}"), notes = try await open("a.md", "# Titel"), plain = try await open("a.txt", "eins")
        let sheet = try await open("a.csv", "Name,Preis\n" + (0..<300).map { "Eintrag \($0),\($0)" }.joined(separator: "\n"))
        #expect([pack, notes, plain, sheet].allSatisfy { $0.mode == .edit && $0.window?.toolbar?.items.contains { $0.itemIdentifier == ScaleControl.item } == true })

        // Return goes on, and at the end it starts again.
        let whole = pack.editor.string as NSString, first = whole.range(of: "Größe"), second = whole.range(of: "größe")
        pack.findInText("grösse nicht da", from: 0)
        pack.findInText("GRÖßE", from: 0)
        #expect(pack.editor.selectedRange() == first && pack.mode == .edit)
        pack.findInText("größe", from: NSMaxRange(first))
        #expect(pack.editor.selectedRange() == second)
        pack.findInText("größe", from: NSMaxRange(second))
        #expect(pack.editor.selectedRange() == first)
        pack.findInText("größe", from: first.location, backwards: true)
        #expect(pack.editor.selectedRange() == second && !pack.hasChanges)

        sheet.mode = .read
        let table = try #require(sheet.sheet)
        try await wait { table.rows.count == 300 && table.view.tableColumns.count == 3 }
        let wide = table.view.tableColumns[1].width, high = table.view.rowHeight, letters = plain.editor.font?.pointSize
        sheet.window?.layoutIfNeeded()
        table.view.scrollRowToVisible(250)
        let top = table.view.row(at: NSPoint(x: 5, y: table.view.visibleRect.minY + 1))
        let control = try #require(sheet.window?.toolbar?.items.first { $0.itemIdentifier == ScaleControl.item }?.view as? ScaleControl)
        for _ in 0..<4 { Scale.larger() }
        #expect(Scale.percent == 175 && control.label(forSegment: 1)?.contains("175") == true)
        #expect(abs(table.view.tableColumns[1].width - wide * 1.75) < 5 && table.view.rowHeight > high * 1.6 && plain.editor.font?.pointSize == (letters ?? 0) * 1.75)
        #expect(abs(table.view.row(at: NSPoint(x: 5, y: table.view.visibleRect.minY + 1)) - top) <= 1, "stays at the same place")
        snapshot(sheet.window?.contentView?.superview, "scale")

        // Two fingers on the table, and the ends of the way.
        final class Pinch: NSEvent { override var magnification: CGFloat { -0.2 }; override var phase: NSEvent.Phase { .changed } }
        table.view.magnify(with: Pinch())
        #expect(Scale.percent == 150)
        for _ in 0..<20 { Scale.smaller() }
        #expect(Scale.percent == 50 && !control.isEnabled(forSegment: 0) && control.isEnabled(forSegment: 2))
        let item = NSMenuItem(title: "", action: #selector(ScaledWindowController.smallerIcons(_:)), keyEquivalent: "")
        #expect(!sheet.validateMenuItem(item) && item.title == Cove.text("Smaller"))
        for _ in 0..<20 { Scale.larger() }
        #expect(Scale.percent == 300)
        sheet.actualSize(nil)
        #expect(Scale.percent == 100 && abs(table.view.tableColumns[1].width - wide) < 12)
        for editor in [pack, notes, plain, sheet] { editor.close() }
    }

    /// Code has numbers beside its lines, each at the height of its line, and the title bar tells where the cursor is.
    @Test func numbersTheLines() async throws {
        defer { cleanUp(); UserDefaults.standard.removeObject(forKey: Settings.lineNumbers) }
        func open(_ name: String, _ content: String) async throws -> TextEditorController {
            let url = root.appending(path: "Ziel/" + name)
            try Data(content.utf8).write(to: url)
            #expect(await OwnWindows.show(url, beside: nil))
            return try #require(TextEditors.shared.open.first { $0.url == url })
        }
        let source = "import Foundation\n\n// " + String(repeating: "Eine lange Zeile, die umbricht. ", count: 12) + "\n" + (4...400).map { "let zahl\($0) = \($0)\n" }.joined()
        let code = try await open("viel.swift", source), window = try #require(code.window), numbers = try #require(code.numbers), view = code.editor
        window.layoutIfNeeded()
        func said(_ line: Int, _ all: Int) -> Bool { window.subtitle.hasPrefix(Cove.text("Line %@ of %@", line.formatted(), all.formatted())) }
        #expect(said(1, 401))
        window.displayIfNeeded()
        /// Whether each number stands where the first letter of its line is.
        func fits() -> Bool {
            let whole = view.string as NSString, shown = numbers.numbers()
            guard shown.count > 5, zip(shown, shown.dropFirst()).allSatisfy({ $0.number + 1 == $1.number }) else { return false }
            // Of a line cut off at the edge only the part in sight is told.
            return shown.filter { $0.base < numbers.bounds.maxY }.allSatisfy { number, base in
                let start = numbers.index.starts[number - 1], place = view.firstRect(forCharacterRange: NSRange(location: start, length: start < whole.length ? 1 : 0), actualRange: nil)
                let y = numbers.convert(numbers.window!.convertPoint(fromScreen: place.origin), from: nil).y
                // The lower edge of a letter is a little below the line it stands on.
                return y - base > -1 && y - base < 9
            }
        }
        #expect(fits() && numbers.numbers().first?.number == 1)
        // The text begins beside the numbers and still ends inside the window.
        #expect(numbers.ruleThickness > 25 && view.convert(NSPoint.zero, to: numbers).x >= numbers.ruleThickness - 1 && view.frame.width <= view.enclosingScrollView!.frame.width - numbers.ruleThickness)
        view.setSelectedRange(NSRange(location: numbers.index.starts[2] + 5, length: 0))
        #expect(said(3, 401))
        window.layoutIfNeeded()
        snapshot(window.contentView?.superview, "numbers")

        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        view.scrollRangeToVisible(view.selectedRange())
        window.layoutIfNeeded()
        #expect(said(401, 401) && numbers.numbers().last?.number == 401 && fits())
        snapshot(window.contentView?.superview, "numbers-end")
        view.insertText("a\nb", replacementRange: view.selectedRange())
        #expect(said(402, 402))
        view.undoManager?.undo()
        #expect(said(401, 401) || said(1, 401) || numbers.index.count == 401)
        Scale.larger()
        window.layoutIfNeeded()
        #expect(fits())
        Scale.set(100)
        UserDefaults.standard.removeObject(forKey: "EditorTextSize")

        // Letters and notes have none, but still tell the line.
        let plain = try await open("brief.txt", "eins\nzwei"), notes = try await open("n.md", "# a\n\nb"), pack = try await open("p.mcmeta", "{\n}")
        #expect(plain.numbers == nil && notes.numbers == nil && pack.numbers != nil && plain.window?.subtitle.contains("2") == true)
        #expect(plain.editor.selectedRange().location == 0 && pack.editor.selectedRange().location == 0)
        // Another program writes more lines into an open file.
        try Data(("{\n" + String(repeating: "\n", count: 40) + "}").utf8).write(to: pack.url)
        pack.lookForChanges()
        try await wait { pack.editor.string.count > 40 }
        #expect(pack.numbers?.index.count == 42 && pack.window?.subtitle.contains(Cove.text("Line %@ of %@", "1", "42")) == true)
        notes.mode = .read
        #expect(notes.window?.subtitle == "Ziel")
        UserDefaults.standard.set(false, forKey: Settings.lineNumbers)
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
        #expect(code.numbers == nil && !code.editor.enclosingScrollView!.rulersVisible)
        view.breakUndoCoalescing()
        FileChanges.shared.answer = { _ in .alertThirdButtonReturn }
        defer { FileChanges.shared.answer = nil }
        #expect(await TextEditors.shared.closeAll())
        for editor in [code, plain, notes, pack] { editor.close() }
    }

    /// The tree of a TOML file with comments: switches, new, renamed and deleted entries.
    @Test func treesCanBeRearranged() async throws {
        defer { cleanUp(); FileChanges.shared.answer = nil }
        let url = root.appending(path: "Ziel/server.toml")
        let start = "# Name des Servers\ntitle = \"Mein Server\"\n\n# Alles zum Netz\n[netz]\n# Welcher Port\n# Range: 1 ~ 65535\nport = 25565\nonline = true # nur geprüfte Spieler\nspieler = [\"Alex\", \"Steve\"]\n\n[welt]\nname = \"Neu\"\ngröße = 1.5\nseit = 2026-12-27\n\n[[mod]]\nid = \"karte\"\nan = true\n\n[[mod]]\nid = \"licht\"\nan = false\n"
        try Data(start.utf8).write(to: url)
        #expect(await OwnWindows.show(url, beside: nil))
        let editor = try #require(TextEditors.shared.open.first { $0.url == url }), window = try #require(editor.window)
        editor.mode = .read
        let tree = try #require(editor.tree), view = tree.view
        try await wait { view.numberOfRows > 10 && view.tableColumns.count == 3 }
        window.layoutIfNeeded()
        func cell(_ row: Int, _ column: Int) -> TreeCell? { view.view(atColumn: column, row: row, makeIfNecessary: true) as? TreeCell }
        func row(_ address: String) -> Int { (0..<view.numberOfRows).first { (view.item(atRow: $0) as? TreeItem).map(tree.address) == address } ?? -1 }
        func item(_ address: String) throws -> TreeItem { try #require(view.item(atRow: row(address)) as? TreeItem) }
        #expect(cell(row("title"), 2)?.field.stringValue == "Name des Servers" && cell(row("netz.port"), 2)?.toolTip == "Welcher Port\nRange: 1 ~ 65535" && cell(row("netz.online"), 2)?.field.stringValue == "nur geprüfte Spieler")
        view.collapseItem(try item("mod[0]"))
        #expect(cell(row("mod[0]"), 1)?.field.stringValue.hasSuffix("id: karte, an: true") == true)
        view.selectRowIndexes([row("netz.port")], byExtendingSelection: false)
        #expect(tree.place.stringValue == "netz.port" && tree.remover.isEnabled)
        window.displayIfNeeded()
        snapshot(window.contentView?.superview, "tree-new")

        // One click on the box.
        let box = try #require(cell(row("netz.online"), 1)?.check)
        #expect(!box.isHidden && box.state == .on && cell(row("netz.port"), 1)?.check.isHidden == true)
        box.performClick(nil)
        #expect(editor.editor.string == start.replacingOccurrences(of: "online = true", with: "online = false") && cell(row("netz.online"), 1)?.check.state == .off)
        view.undo(nil)
        try await wait { editor.editor.string == start && cell(row("netz.online"), 1)?.check.state == .on }

        // A new number: first its name, then its value.
        func type(_ text: String) throws { let typing = try #require(window.firstResponder as? NSTextView); typing.selectAll(nil); typing.insertText(text, replacementRange: typing.selectedRange()); typing.insertNewline(nil) }
        tree.add(.number, at: try item("netz.port"))
        #expect(row("netz." + Cove.text("new")) == row("netz.port") + 1)
        try type("grenze")
        try await wait { row("netz.grenze") > 0 && window.firstResponder is NSTextView }
        try type("20")
        try await wait { window.firstResponder === view }
        #expect(editor.editor.string == start.replacingOccurrences(of: "port = 25565\n", with: "port = 25565\ngrenze = 20\n"))
        // Into an open list, and beside a folded group.
        tree.add(.text, at: try item("netz.spieler"))
        try type("Kai")
        #expect(editor.editor.string.contains("[\"Alex\", \"Steve\", \"Kai\"]"))
        tree.edit(row("welt.name"), name: true)
        try type("größe")
        #expect(editor.editor.string.contains("name = \"Neu\""), "the name is taken")
        try await wait { window.firstResponder === view }
        tree.edit(row("welt.name"), name: true)
        try type("titel")
        #expect(editor.editor.string.contains("titel = \"Neu\"") && row("welt.titel") > 0)

        // Deleting takes the comments along, and folded groups stay folded.
        tree.delete(try item("netz.port"))
        let folded = try item("mod[0]")
        #expect(!editor.editor.string.contains("Range") && row("netz.port") < 0 && !view.isItemExpanded(folded) && view.selectedRow > 0)
        tree.delete(try item("mod[1]"))
        #expect(!editor.editor.string.contains("licht") && editor.editor.string.contains("karte"))
        for _ in 0..<6 { view.undo(nil) }
        try await wait { editor.editor.string == start && row("netz.port") > 0 }
        #expect(!editor.hasChanges)
        editor.close()

        // Without comments there is no column for them.
        let plain = root.appending(path: "Ziel/a.json")
        try Data("{\"a\": {\"b\": null}}".utf8).write(to: plain)
        #expect(await OwnWindows.show(plain, beside: nil))
        let other = try #require(TextEditors.shared.open.first { $0.url == plain })
        other.mode = .read
        try await wait { other.tree?.view.numberOfRows == 2 }
        #expect(other.tree?.view.tableColumns.count == 2)
        other.close()
    }
}
