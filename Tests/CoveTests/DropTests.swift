import AppKit
import Testing
@testable import Cove
import CoveCore

/// Stands in for the mouse: says what is being dragged and which operations the source allows.
@MainActor
final class FakeDrag: NSObject, @MainActor NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingSourceOperationMask: NSDragOperation
    let draggingSequenceNumber = Int.random(in: 1..<1_000_000)

    init(_ urls: [URL], _ mask: NSDragOperation) {
        draggingPasteboard = NSPasteboard.withUniqueName()
        draggingSourceOperationMask = mask
        super.init()
        draggingPasteboard.write(files: urls)
    }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to point: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

/// One at a time, because undo is shared by the whole app.
@Suite(.serialized) enum AppTests {}

extension AppTests {
    @MainActor @Suite(.serialized)
    struct DropTests {
        let root: URL
        let list = FolderViewController()
        let all: NSDragOperation = [.copy, .move, .generic]

        /// a.txt, b.txt, Ordner/innen/tief.txt and Ziel, in a throwaway folder.
        init() async throws {
            let made = FileManager.default.temporaryDirectory.appending(path: "cove-drop-\(UUID().uuidString)")
            for folder in ["Ordner/innen", "Ziel"] {
                try FileManager.default.createDirectory(at: made.appending(path: folder), withIntermediateDirectories: true)
            }
            root = URL(filePath: DirectoryReader.canonicalPath(made))
            for file in ["a.txt", "b.txt", "Ordner/innen/tief.txt"] { try Data(file.utf8).write(to: root.appending(path: file)) }
            list.view.frame = NSRect(x: 0, y: 0, width: 800, height: 500)
            list.show(root)
            try await wait { list.outline.numberOfRows == 4 }
        }

        func cleanUp() {
            list.stop()
            try? FileManager.default.removeItem(at: root)
        }

        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
            #expect(condition(), "waited too long")
        }

        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appending(path: path).path) }

        /// The list row that shows a file, or nil for the empty space below the rows.
        func row(_ name: String?) -> Any? {
            guard let name else { return nil }
            for row in 0..<list.outline.numberOfRows {
                let cell = list.outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView
                if cell?.textField?.stringValue == name { return list.outline.item(atRow: row) }
            }
            Issue.record("no row \(name)")
            return nil
        }

        private func verdict(_ drag: FakeDrag, on name: String?) -> NSDragOperation {
            list.outlineView(list.outline, validateDrop: drag, proposedItem: row(name), proposedChildIndex: NSOutlineViewDropOnItemIndex)
        }

        @Test func rules() async throws {
            defer { cleanUp() }
            let a = root.appending(path: "a.txt"), folder = root.appending(path: "Ordner")
            #expect(verdict(FakeDrag([a], all), on: "Ziel") == .move, "same disk moves")
            #expect(verdict(FakeDrag([a], .copy), on: "Ziel") == .copy, "Option copies")
            #expect(verdict(FakeDrag([a], .generic), on: "Ziel") == .move, "Command moves")
            #expect(verdict(FakeDrag([a], all), on: nil) == [], "already in this folder")
            #expect(verdict(FakeDrag([a], all), on: "b.txt") == [], "a file is not a target, its folder is")
            #expect(verdict(FakeDrag([a], .copy), on: nil) == .copy, "Option in the same folder duplicates")
            #expect(verdict(FakeDrag([folder], all), on: "Ordner") == [], "not into itself")
            #expect(verdict(FakeDrag([folder], .copy), on: "Ordner") == [], "not even as a copy")
            #expect(verdict(FakeDrag([], all), on: "Ziel") == [])
            #expect(verdict(FakeDrag([URL(filePath: "/System/Library/CoreServices/SystemVersion.plist")], .copy), on: "Ziel") == .copy)
        }

        /// Something that the source doesn't allow is refused by macOS.
        @Test func trashInTheSidebarTakesOwnFiles() {
            defer { cleanUp() }
            let a = root.appending(path: "a.txt")
            #expect(all.contains(SidebarViewController.toTrash(FakeDrag([a], all))) && SidebarViewController.toTrash(FakeDrag([a], all)) != [])
            #expect(SidebarViewController.toTrash(FakeDrag([a], [.move])) == .move && SidebarViewController.toTrash(FakeDrag([a], [.copy, .move, .generic, .delete])) == .generic)
            #expect(SidebarViewController.toTrash(FakeDrag([a], .delete)) == .delete && SidebarViewController.toTrash(FakeDrag([a], .copy)) == [])
        }

        @Test func dropMovesThenUndoBringsBack() async throws {
            defer { cleanUp() }
            let files = [root.appending(path: "a.txt"), root.appending(path: "Ordner"), root.appending(path: "Ordner/innen/tief.txt")]
            #expect(list.outlineView(list.outline, acceptDrop: FakeDrag(files, all), item: row("Ziel"), childIndex: NSOutlineViewDropOnItemIndex))
            try await wait { exists("Ziel/a.txt") && exists("Ziel/Ordner/innen/tief.txt") && list.outline.numberOfRows == 2 }
            #expect(!exists("a.txt") && !exists("Ordner"))
            #expect(!exists("Ziel/tief.txt"), "a file inside a dragged folder goes along with the folder")

            FileChanges.shared.undo(window: nil)
            try await wait { exists("a.txt") && exists("Ordner/innen/tief.txt") && list.outline.numberOfRows == 4 }
            #expect(!exists("Ziel/a.txt"))
            FileChanges.shared.redo(window: nil)
            try await wait { exists("Ziel/a.txt") && !exists("a.txt") }
        }

        @Test func optionDropCopies() async throws {
            defer { cleanUp() }
            let drag = FakeDrag([root.appending(path: "a.txt")], .copy)
            #expect(list.outlineView(list.outline, acceptDrop: drag, item: row("Ziel"), childIndex: NSOutlineViewDropOnItemIndex))
            try await wait { exists("Ziel/a.txt") }
            #expect(exists("a.txt"))
        }

        @Test func rowsOfferTheirFiles() async throws {
            defer { cleanUp() }
            let writer = list.outlineView(list.outline, pasteboardWriterForItem: try #require(row("a.txt")))
            #expect((writer as? NSURL)?.path == root.appending(path: "a.txt").path)
        }
    }
}
