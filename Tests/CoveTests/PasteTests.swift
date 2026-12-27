import AppKit
import Testing
@testable import Cove
@testable import CoveCore

extension AppTests {
    /// Copy, paste and the question about taken names, in a real window with a private clipboard and Trash.
    @MainActor @Suite(.serialized)
    struct PasteTests {
        let root: URL
        let trash: URL
        let controller: BrowserWindowController

        /// Closing a question stops the innermost run loop. Without a running app that would be the test
        /// process's only one, and it would quit halfway through and still look successful.
        static let appIsRunning: Bool = {
            NSApplication.shared.setActivationPolicy(.prohibited)
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                MainActor.assumeIsolated { NSApplication.shared.run() }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
            return true
        }()

        init() async throws {
            _ = Self.appIsRunning
            try await Self.wait { NSApplication.shared.isRunning }
            setenv("COVE_PASTEBOARD", "cove-tests-\(getpid())", 1)
            try #require(NSPasteboard.forFiles.name != NSPasteboard.general.name, "never touch the user's clipboard")
            root = URL(filePath: DirectoryReader.canonicalPath(FileManager.default.temporaryDirectory)).appending(path: "cove-paste-\(UUID().uuidString)")
            trash = root.appending(path: "trash")
            for folder in ["trash", "Quelle", "Ziel"] {
                try FileManager.default.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
            }
            for name in ["a.txt", "b.txt"] {
                try Data("neu".utf8).write(to: root.appending(path: "Quelle/\(name)"))
                try Data("alt".utf8).write(to: root.appending(path: "Ziel/\(name)"))
            }
            let trash = trash
            FileChanges.shared.files = FileOperations(trash: { url in
                let target = trash.appending(path: UUID().uuidString)
                try FileManager.default.moveItem(at: url, to: target)
                return target
            })
            controller = BrowserWindowController(folder: root.appending(path: "Ziel"))
            controller.window?.orderBack(nil)
            NSPasteboard.forFiles.write(files: ["a.txt", "b.txt"].map { root.appending(path: "Quelle/\($0)") })
        }

        @Test func cutFilesMoveOnce() async throws {
            defer { cleanUp() }
            func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appending(path: path).path) }
            let file = root.appending(path: "Quelle/c.txt")
            try Data("c".utf8).write(to: file)
            let source = BrowserWindowController(folder: root.appending(path: "Quelle"))
            defer { source.close() }
            try await wait { source.list.root.children?.contains { $0.url.lastPathComponent == "c.txt" } == true }
            source.list.reveal([file])
            source.list.view.layoutSubtreeIfNeeded()
            try await wait { source.list.cut(nil); return NSPasteboard.forFiles.isCut }
            #expect(NSPasteboard.forFiles.isCut && NSPasteboard.forFiles.files.map(\.lastPathComponent) == ["c.txt"])
            // Nothing has happened yet, the file is only pale.
            #expect(exists("Quelle/c.txt"))
            let item = try #require(source.list.root.children?.first { $0.url.lastPathComponent == "c.txt" }?.item)
            #expect(source.list.paleness(item) < 1)

            controller.paste(nil)
            try await wait { exists("Ziel/c.txt") && !exists("Quelle/c.txt") && !NSPasteboard.forFiles.hasFiles }
            #expect(source.list.paleness(item) == 1)

            // Copying afterwards copies again.
            NSPasteboard.forFiles.write(cut: [root.appending(path: "Ziel/c.txt")])
            NSPasteboard.forFiles.write(files: [root.appending(path: "Ziel/c.txt")])
            #expect(!NSPasteboard.forFiles.isCut)
        }

        @Test func newFilesAreMadeAndUndone() async throws {
            defer { cleanUp() }
            let folder = root.appending(path: "Quelle", directoryHint: .isDirectory), changes = FileChanges.shared
            let first = await changes.makeFile(.markdown, in: folder, window: nil), second = await changes.makeFile(.markdown, in: folder, window: nil)
            #expect(first.count == 1 && second.count == 1 && first != second)
            #expect((first + second).allSatisfy { $0.pathExtension == "md" && FileManager.default.fileExists(atPath: $0.path) })
            let word = try #require(await changes.makeFile(.word, in: folder, window: nil).first)
            #expect(try Data(contentsOf: word) == NewFile.word.contents)
            changes.undo(window: nil)
            try await wait { !FileManager.default.fileExists(atPath: word.path) }
        }

        /// Text and Markdown from the start, Office files on request, and any other kind can be added.
        @Test func newFileKindsCanBeChosen() async throws {
            func forget() { for key in ["NewFileKinds", "NewFileKindsShown"] { UserDefaults.standard.removeObject(forKey: key) } }
            forget()
            defer { forget(); cleanUp() }
            let menu = NSMenu()
            func offered() -> [String] { NewFile.fill(menu); return menu.items.compactMap { $0.representedObject as? String } }
            #expect(offered() == ["txt", "md"] && menu.items.last?.action == #selector(AppDelegate.showSettings(_:)))
            let state = SettingsState()
            state.kindsShown.insert("xlsx")
            state.newEnding = " .McMeta "
            state.addKind()
            #expect(offered() == ["txt", "md", "xlsx", "mcmeta"] && state.newEnding.isEmpty)
            for wrong in ["", ".", "a/b", "a:b", "mcmeta", "TXT", "zwei wörter"] { state.newEnding = wrong; #expect(state.newKind == nil, "\(wrong)") }
            state.kinds.swapAt(0, 5)
            state.kindsShown.remove("txt")
            #expect(offered() == ["mcmeta", "md", "xlsx"] && SettingsState().kinds == state.kinds)
            let own = try #require(NewFile.own("mcmeta")), made = await FileChanges.shared.makeFile(own, in: root.appending(path: "Quelle", directoryHint: .isDirectory), window: nil)
            #expect(made.first?.pathExtension == "mcmeta" && own.contents.isEmpty)
            state.remove(own)
            for kind in state.kinds { state.kindsShown.remove(kind.ending) }
            #expect(offered().isEmpty && menu.items.count == 1 && state.kinds.count == 5)
        }

        func cleanUp() {
            controller.close()
            FileChanges.shared.files = FileOperations()
            NSPasteboard.forFiles.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }

        func wait(_ condition: () -> Bool) async throws { try await Self.wait(condition) }
        static func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<250 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
            #expect(condition(), "waited too long")
        }

        func text(_ path: String) -> String? { try? String(contentsOf: root.appending(path: path), encoding: .utf8) }
        func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Ziel").path).sorted() }
        func idle() -> Bool { FileChanges.shared.activities.isEmpty && controller.window?.attachedSheet == nil }

        /// Answers the open question by pressing a real button, after ticking "do the same for all" if asked.
        func answer(_ title: String, forAll: Bool = false) async throws {
            try await wait { controller.window?.attachedSheet != nil }
            func buttons(in view: NSView) -> [NSButton] { view.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? buttons(in: $0) } }
            let sheet = try #require(controller.window?.attachedSheet)
            let found = buttons(in: try #require(sheet.contentView))
            if forAll { try #require(found.first { $0.title == "Do the same for all other items" }).performClick(nil) }
            try #require(found.first { $0.title == title }, "\(found.map(\.title))").performClick(nil)
            try await wait { controller.window?.attachedSheet !== sheet }
        }

        @Test func replaceAllThenUndo() async throws {
            defer { cleanUp() }
            controller.paste(nil)
            try await answer("Replace", forAll: true)
            try await wait { text("Ziel/a.txt") == "neu" && text("Ziel/b.txt") == "neu" && idle() }
            #expect(text("Quelle/a.txt") == "neu", "pasting copies")
            #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).count == 2, "both old files are in the Trash")
            FileChanges.shared.undo(window: nil)
            try await wait { text("Ziel/a.txt") == "alt" && text("Ziel/b.txt") == "alt" && idle() }
            #expect(try names() == ["a.txt", "b.txt"])
        }

        @Test func answersForEachItem() async throws {
            defer { cleanUp() }
            controller.paste(nil)
            try await answer("Keep Both")
            try await answer("Skip")
            try await wait { text("Ziel/a 2.txt") == "neu" && idle() }
            #expect(try names() == ["a 2.txt", "a.txt", "b.txt"])
            #expect(text("Ziel/a.txt") == "alt")
        }

        @Test func cancelChangesNothing() async throws {
            defer { cleanUp() }
            controller.pasteMoving(nil)
            // The first answer must not be carried out when the second question is cancelled.
            try await answer("Replace")
            try await answer("Cancel")
            try await Task.sleep(for: .milliseconds(200))
            #expect(idle())
            #expect(try names() == ["a.txt", "b.txt"])
            #expect(text("Ziel/a.txt") == "alt" && text("Quelle/a.txt") == "neu")
        }

        @Test func movingPaste() async throws {
            defer { cleanUp() }
            controller.pasteMoving(nil)
            try await answer("Keep Both", forAll: true)
            try await wait { text("Ziel/b 2.txt") == "neu" && idle() }
            #expect(text("Quelle/a.txt") == nil && text("Quelle/b.txt") == nil)
        }
    }
}
