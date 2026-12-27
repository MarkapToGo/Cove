import Foundation
import Testing
@testable import CoveCore

/// A throwaway folder with its own Trash. The real Trash is never used.
final class Workbench {
    let box: Sandbox
    let ops: FileOperations
    let trash: URL
    var root: URL { box.url }

    init() throws {
        box = try Sandbox()
        let trash = box.url.deletingLastPathComponent().appending(path: "cove-test-trash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        self.trash = trash
        ops = FileOperations(trash: { url in
            let target = trash.appending(path: UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        })
    }
    deinit { try? FileManager.default.removeItem(at: trash) }

    @discardableResult
    func file(_ path: String, _ text: String) throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }
    @discardableResult
    func folder(_ path: String) throws -> URL { try box.folder(path) }

    func text(_ path: String) -> String? { try? String(contentsOf: root.appending(path: path), encoding: .utf8) }

    /// Every path below the root with its contents, to compare before and after.
    func snapshot() -> [String: String] {
        let base = DirectoryReader.canonicalPath(root)
        var found: [String: String] = [:]
        for case let path as String in FileManager.default.enumerator(atPath: base)! {
            var isFolder: ObjCBool = false
            FileManager.default.fileExists(atPath: base + "/" + path, isDirectory: &isFolder)
            found[path] = isFolder.boolValue ? "folder" : "file:" + ((try? String(contentsOfFile: base + "/" + path, encoding: .utf8)) ?? "?")
        }
        return found
    }
}

struct FileOperationsTests {
    func check(_ outcome: FileOperations.Outcome, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(outcome.failures.isEmpty, "\(outcome.failures)", sourceLocation: sourceLocation)
        #expect(!outcome.wasCancelled, sourceLocation: sourceLocation)
    }

    /// Undo must bring back exactly what was there, and redo must repeat it.
    func checkUndoAndRedo(_ bench: Workbench, before: [String: String], _ outcome: FileOperations.Outcome, sourceLocation: SourceLocation = #_sourceLocation) {
        let after = bench.snapshot()
        let undone = bench.ops.reverse(outcome.steps)
        check(undone, sourceLocation: sourceLocation)
        #expect(bench.snapshot() == before, "undo", sourceLocation: sourceLocation)
        let redone = bench.ops.reverse(undone.steps)
        check(redone, sourceLocation: sourceLocation)
        #expect(bench.snapshot() == after, "redo", sourceLocation: sourceLocation)
        check(bench.ops.reverse(redone.steps), sourceLocation: sourceLocation)
        #expect(bench.snapshot() == before, "undo again", sourceLocation: sourceLocation)
    }

    @Test func newFolders() throws {
        let bench = try Workbench()
        let before = bench.snapshot()
        let first = bench.ops.createFolder(in: bench.root, named: "Neuer Ordner")
        let second = bench.ops.createFolder(in: bench.root, named: "Neuer Ordner")
        #expect(second.results.first?.lastPathComponent == "Neuer Ordner 2")
        var both = first
        both.steps += second.steps
        checkUndoAndRedo(bench, before: before, both)
    }

    @Test func renaming() throws {
        let bench = try Workbench()
        let file = try bench.file("alt.txt", "a")
        try bench.file("besetzt.txt", "b")
        let before = bench.snapshot()

        let taken = bench.ops.rename(file, to: "besetzt.txt")
        #expect(taken.failures.first?.error as? FileOperations.Problem == .nameTaken)
        #expect(bench.snapshot() == before, "a taken name changes nothing")

        let renamed = bench.ops.rename(file, to: "Teil 1/2.txt")
        check(renamed)
        #expect(bench.text("Teil 1:2.txt") == "a")
        checkUndoAndRedo(bench, before: before, renamed)

        let upper = bench.ops.rename(file, to: "ALT.txt")
        check(upper)
        #expect(try FileManager.default.contentsOfDirectory(atPath: bench.root.path).contains("ALT.txt"))
        checkUndoAndRedo(bench, before: before, upper)
    }

    @Test(arguments: ["", "  ", ".", "..", "a:b", String(repeating: "ä", count: 128)])
    func badNamesChangeNothing(name: String) throws {
        let bench = try Workbench()
        let file = try bench.file("a.txt", "a")
        #expect(bench.ops.rename(file, to: name).failures.count == 1)
        #expect(bench.text("a.txt") == "a")
    }

    @Test func copyAndMoveIntoFolder() throws {
        for move in [false, true] {
            let bench = try Workbench()
            let file = try bench.file("a.txt", "a")
            try bench.file("Ordner/innen/tief.txt", "tief")
            let target = try bench.folder("Ziel")
            let before = bench.snapshot()
            let outcome = bench.ops.transfer([file, bench.root.appending(path: "Ordner")], to: target, move: move, copyWord: "Kopie")
            check(outcome)
            #expect(bench.text("Ziel/a.txt") == "a")
            #expect(bench.text("Ziel/Ordner/innen/tief.txt") == "tief")
            #expect((bench.text("a.txt") == nil) == move)
            #expect(outcome.results.count == 2)
            checkUndoAndRedo(bench, before: before, outcome)
        }
    }

    @Test func nameClashes() throws {
        for move in [false, true] {
            for choice in [FileOperations.Choice.keepBoth, .replace, .skip] {
                let bench = try Workbench()
                let file = try bench.file("a.txt", "neu")
                try bench.file("Ziel/a.txt", "alt")
                let target = bench.root.appending(path: "Ziel")
                let before = bench.snapshot()
                #expect(FileOperations.conflicts([file], in: target) == [file])
                let outcome = bench.ops.transfer([file], to: target, move: move, choices: [file: choice], copyWord: "Kopie")
                check(outcome)
                switch choice {
                case .keepBoth:
                    #expect(bench.text("Ziel/a.txt") == "alt")
                    #expect(bench.text("Ziel/a 2.txt") == "neu")
                case .replace:
                    #expect(bench.text("Ziel/a.txt") == "neu")
                    let kept = try FileManager.default.contentsOfDirectory(at: bench.trash, includingPropertiesForKeys: nil)
                    #expect(try kept.map { try String(contentsOf: $0, encoding: .utf8) } == ["alt"], "the old file is in the Trash")
                case .skip:
                    #expect(bench.snapshot() == before)
                }
                checkUndoAndRedo(bench, before: before, outcome)
            }
        }
    }

    @Test func twoItemsWithTheSameNameKeepBoth() throws {
        let bench = try Workbench()
        let one = try bench.file("eins/a.txt", "1"), two = try bench.file("zwei/a.txt", "2")
        let target = try bench.folder("Ziel")
        try bench.file("Ziel/a.txt", "alt")
        // "Replace all" replaces the old file, but never the item that was dropped along with it.
        check(bench.ops.transfer([one, two], to: target, move: true, choices: [one: .replace, two: .replace], copyWord: "Kopie"))
        #expect(bench.text("Ziel/a.txt") == "1")
        #expect(bench.text("Ziel/a 2.txt") == "2")
    }

    /// Most disks take both for the same name. The first one must not end up in the Trash.
    @Test func replacingKeepsWhatWasPlacedAMomentAgo() throws {
        let bench = try Workbench()
        let urls = [try bench.file("eins/foto.jpg", "eins"), try bench.file("zwei/Foto.JPG", "zwei")]
        try bench.file("ziel/foto.jpg", "alt")
        let before = bench.snapshot()
        let outcome = bench.ops.transfer(urls, to: bench.root.appending(path: "ziel"), move: false, choices: [urls[0]: .replace, urls[1]: .replace], copyWord: "Kopie")
        check(outcome)
        #expect(bench.text("ziel/foto.jpg") == "eins" && outcome.results.count == 2)
        #expect(Set(outcome.results.compactMap { try? String(contentsOf: $0, encoding: .utf8) }) == ["eins", "zwei"])
        checkUndoAndRedo(bench, before: before, outcome)
    }

    /// Runs when COVE_CASE_DISK names a throwaway disk that tells "A" from "a": scripts/test-other-disks.sh sets one up.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["COVE_CASE_DISK"] != nil), .timeLimit(.minutes(1)))
    func renamingEndsWhenANameIsTaken() throws {
        let disk = URL(filePath: ProcessInfo.processInfo.environment["COVE_CASE_DISK"]!)
        let names = ["a.txt", "A.txt", "x.txt"]
        for name in names { try Data(name.utf8).write(to: disk.appending(path: name)) }
        // "A.txt" is none of the files that get new names, so nobody makes room for "x.txt".
        let outcome = FileOperations().rename([(disk.appending(path: "x.txt"), "A.txt"), (disk.appending(path: "a.txt"), "c.txt")])
        #expect(outcome.failures.first?.error as? FileOperations.Problem == .nameTaken && outcome.steps.isEmpty)
        for name in names { #expect(try String(contentsOf: disk.appending(path: name), encoding: .utf8) == name) }
    }

    @Test func foldersCannotGoIntoThemselves() throws {
        let bench = try Workbench()
        try bench.file("Ordner/innen/tief.txt", "tief")
        let folder = bench.root.appending(path: "Ordner")
        let link = bench.root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.appending(path: "innen"))
        let before = bench.snapshot()
        for target in [folder, folder.appending(path: "innen"), link, bench.root.appending(path: "ORDNER/innen")] {
            for move in [false, true] {
                let outcome = bench.ops.transfer([folder], to: target, move: move, copyWord: "Kopie")
                #expect(outcome.failures.first?.error as? FileOperations.Problem == .intoItself)
            }
        }
        #expect(bench.snapshot() == before)
    }

    @Test func replacingTheFolderThatHoldsTheItemIsRefused() throws {
        let bench = try Workbench()
        let inner = try bench.file("Ordner/Ordner", "wichtig")
        for move in [false, true] {
            let before = bench.snapshot()
            let outcome = bench.ops.transfer([inner], to: bench.root, move: move, choices: [inner: .replace], copyWord: "Kopie")
            #expect(outcome.failures.first?.error as? FileOperations.Problem == .wouldReplaceItsOwnFolder)
            #expect(bench.snapshot() == before)
        }
    }

    /// Runs when COVE_OTHER_DISK names a throwaway disk: scripts/test-other-disks.sh sets one up.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["COVE_OTHER_DISK"] != nil))
    func betweenDisks() throws {
        let disk = URL(filePath: ProcessInfo.processInfo.environment["COVE_OTHER_DISK"]!)
        // The last time through a link on this disk, as with a Downloads folder that was moved to another one.
        for (move, isLinked) in [(false, false), (true, false), (true, true)] {
            for choice in [FileOperations.Choice.keepBoth, .replace] {
                let bench = try Workbench()
                let real = disk.appending(path: UUID().uuidString), link = FileManager.default.temporaryDirectory.appending(path: "CoveLink-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
                try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
                defer { try? FileManager.default.removeItem(at: link) }
                let there = isLinked ? link : real
                let file = try bench.file("a.txt", "neu")
                try bench.file("Ordner/innen/tief.txt", "tief")
                try Data("alt".utf8).write(to: there.appending(path: "a.txt"))
                func text(_ path: String) -> String? { try? String(contentsOf: there.appending(path: path), encoding: .utf8) }
                let before = bench.snapshot()
                let outcome = bench.ops.transfer([file, bench.root.appending(path: "Ordner")], to: there, move: move, choices: [file: choice], copyWord: "Kopie")
                check(outcome)
                #expect(text(choice == .replace ? "a.txt" : "a 2.txt") == "neu")
                #expect(text("Ordner/innen/tief.txt") == "tief")
                #expect((bench.text("a.txt") == nil) == move)
                check(bench.ops.rename(there.appending(path: "a.txt"), to: "A.txt"))
                check(bench.ops.rename(there.appending(path: "A.txt"), to: "a.txt"))
                #expect(bench.ops.rename(there.appending(path: "a.txt"), to: "Ordner").failures.count == 1)
                check(bench.ops.reverse(outcome.steps))
                #expect(bench.snapshot() == before)
                #expect(text("a.txt") == "alt")
                let left = try FileManager.default.contentsOfDirectory(atPath: there.path).filter { !$0.hasPrefix("._") }
                #expect(left == ["a.txt"], "\(left)")
            }
        }
    }

    /// The disk behind the link counts, or moving there would fail. "/dev" is always one of its own.
    @Test func linkToAnotherDisk() throws {
        let bench = try Workbench(), file = try bench.file("a.txt", "x"), link = bench.root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(filePath: "/dev"))
        #expect(FileOperations.areOnDisk(of: bench.root, [file, link]))
        #expect(!FileOperations.areOnDisk(of: link, [file]) && FileOperations.areOnDisk(of: link, [URL(filePath: "/dev/null")]))
        #expect(FileOperations.takesTime([file], to: link, move: true) && !FileOperations.takesTime([file], to: bench.root, move: true))
    }

    @Test func duplicates() throws {
        let bench = try Workbench()
        let file = try bench.file("Plan.pdf", "x")
        let folder = try bench.folder("Ordner v1.2")
        let before = bench.snapshot()
        var all = bench.ops.duplicate([file, folder], copyWord: "Kopie")
        check(all)
        #expect(all.results.map(\.lastPathComponent) == ["Plan Kopie.pdf", "Ordner v1.2 Kopie"])
        let again = bench.ops.transfer([file], to: bench.root, move: false, copyWord: "Kopie")
        #expect(again.results.map(\.lastPathComponent) == ["Plan Kopie 2.pdf"])
        all.steps += again.steps
        checkUndoAndRedo(bench, before: before, all)
    }

    @Test func movingWithinTheSameFolderDoesNothing() throws {
        let bench = try Workbench()
        let file = try bench.file("a.txt", "a")
        #expect(bench.ops.transfer([file], to: bench.root, move: true, copyWord: "Kopie").steps.isEmpty)
        #expect(bench.text("a.txt") == "a")
    }

    @Test func trashAndBack() throws {
        let bench = try Workbench()
        let file = try bench.file("a.txt", "a")
        try bench.file("Ordner/b.txt", "b")
        let before = bench.snapshot()
        let outcome = bench.ops.moveToTrash([file, bench.root.appending(path: "Ordner")])
        check(outcome)
        #expect(bench.snapshot().isEmpty)
        checkUndoAndRedo(bench, before: before, outcome)
    }

    @Test func undoNeverOverwrites() throws {
        let bench = try Workbench()
        let file = try bench.file("a.txt", "erste")
        let outcome = bench.ops.moveToTrash([file])
        try bench.file("a.txt", "zweite")
        let undone = bench.ops.reverse(outcome.steps)
        #expect(undone.failures.first?.error as? FileOperations.Problem == .nameTaken)
        #expect(bench.text("a.txt") == "zweite")
        guard case .trashed(_, let trash)? = outcome.steps.first else { Issue.record("no step"); return }
        #expect(try String(contentsOf: trash, encoding: .utf8) == "erste", "the first file is still in the Trash")
    }

    @Test func linksAndLockedFilesAndAttributesSurviveCopying() throws {
        let bench = try Workbench()
        let file = try bench.file("a.txt", "a")
        let link = bench.root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let locked = try bench.file("locked.txt", "l")
        let date = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: date, .immutable: true], ofItemAtPath: locked.path)
        let target = try bench.folder("Ziel")
        check(bench.ops.transfer([link, locked], to: target, move: false, copyWord: "Kopie"))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: target.path + "/link").hasSuffix("a.txt"), "the link is copied, not its target")
        let attributes = try FileManager.default.attributesOfItem(atPath: target.path + "/locked.txt")
        #expect(attributes[.immutable] as? Bool == true)
        #expect(attributes[.modificationDate] as? Date == date)
        for path in [locked.path, target.path + "/locked.txt"] {
            try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: path)
        }
    }

    @Test func failuresLeaveNothingBehind() throws {
        let bench = try Workbench()
        let file = try bench.file("a.txt", "a")
        let good = try bench.file("b.txt", "b")
        let target = try bench.folder("Ziel")
        let missing = bench.root.appending(path: "weg.txt")
        let outcome = bench.ops.transfer([missing, good], to: target, move: false, copyWord: "Kopie")
        #expect(outcome.failures.map(\.url) == [missing])
        #expect(bench.text("Ziel/b.txt") == "b", "one failure does not stop the rest")

        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: target.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path) }
        let before = bench.snapshot()
        for move in [false, true] {
            #expect(bench.ops.transfer([file], to: target, move: move, copyWord: "Kopie").failures.count == 1)
        }
        #expect(bench.snapshot() == before)
    }

    @Test func aFailedReplaceRestoresTheOldFile() throws {
        let bench = try Workbench()
        let source = try bench.file("Quelle/a.txt", "neu")
        try bench.file("Ziel/a.txt", "alt")
        // The source folder is read-only, so the move fails after the old file went to the Trash.
        let quelle = bench.root.appending(path: "Quelle")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: quelle.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: quelle.path) }
        let before = bench.snapshot()
        let outcome = bench.ops.transfer([source], to: bench.root.appending(path: "Ziel"), move: true, choices: [source: .replace], copyWord: "Kopie")
        #expect(outcome.failures.count == 1)
        #expect(outcome.steps.isEmpty)
        #expect(bench.snapshot() == before)
    }

    @Test func cancellingLeavesNoPartialCopy() throws {
        let bench = try Workbench()
        for i in 0..<300 { try bench.file("Viele/\(i).txt", "\(i)") }
        let target = try bench.folder("Ziel")
        let before = bench.snapshot()
        let cancellation = FileOperations.Cancellation()
        let outcome = bench.ops.transfer(
            [bench.root.appending(path: "Viele")], to: target, move: false, copyWord: "Kopie",
            cancellation: cancellation, progress: { _, _ in cancellation.cancel() }
        )
        #expect(outcome.wasCancelled && outcome.steps.isEmpty && outcome.failures.isEmpty)
        #expect(bench.snapshot() == before)
    }
}

struct EjectTests {
    /// Runs only from test-other-disks.sh, with a throwaway disk image.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["COVE_EJECT_DISK"] != nil))
    func ejectsDisk() throws {
        let disk = URL(filePath: ProcessInfo.processInfo.environment["COVE_EJECT_DISK"]!, directoryHint: .isDirectory)
        let name = try disk.resourceValues(forKeys: [.volumeNameKey]).volumeName
        try #require(name == "COVEEJECT", "only ever eject the disk image made for this")
        let file = disk.appending(path: "offen.txt")
        try Data("x".utf8).write(to: file)
        let open = try FileHandle(forReadingFrom: file)
        #expect(throws: (any Error).self) { try FileOperations.eject(disk) }
        try open.close()
        try FileOperations.eject(disk)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}
