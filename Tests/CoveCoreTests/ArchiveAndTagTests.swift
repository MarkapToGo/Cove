import Foundation
import Testing
@testable import CoveCore

struct ArchiveAndTagTests {
    private let root: URL
    private let files: FileOperations

    init() throws {
        root = URL(filePath: DirectoryReader.canonicalPath(FileManager.default.temporaryDirectory)).appending(path: "CoveArchive-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "trash"), withIntermediateDirectories: true)
        let trash = root.appending(path: "trash")
        files = FileOperations(trash: { url in
            let target = trash.appending(path: UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        })
    }

    private func write(_ path: String, _ text: String) throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func read(_ path: String) -> String? { try? String(contentsOf: root.appending(path: path), encoding: .utf8) }
    private func names(_ path: String = "") throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: root.appending(path: path).path).filter { $0 != "trash" }.sorted() }
    private func cleanUp() { try? FileManager.default.removeItem(at: root) }

    @Test func packsAndUnpacks() throws {
        defer { cleanUp() }
        _ = try write("Übung/Grüße 日本.txt", "hallo")
        try FileManager.default.createSymbolicLink(atPath: root.appending(path: "Übung/link").path, withDestinationPath: "Grüße 日本.txt")
        let one = try write("-rf.txt", "eins")

        let packed = files.compress([root.appending(path: "Übung")], in: root, named: "Übung")
        #expect(packed.failures.isEmpty && packed.results.map(\.lastPathComponent) == ["Übung.zip"])
        // The same name again gets a number, nothing is replaced.
        #expect(files.compress([root.appending(path: "Übung"), one], in: root, named: "Übung").results.map(\.lastPathComponent) == ["Übung 2.zip"])

        // One folder inside comes out alone, beside the one that is there.
        let out = files.extract([root.appending(path: "Übung.zip")])
        #expect(out.failures.isEmpty && out.results.map(\.lastPathComponent) == ["Übung 2"])
        #expect(read("Übung 2/Grüße 日本.txt") == "hallo" && read("Übung 2/link") == "hallo")
        // Several items get a folder named like the archive.
        let several = files.extract([root.appending(path: "Übung 2.zip")])
        #expect(several.results.map(\.lastPathComponent) == ["Übung 2 2"] && read("Übung 2 2/-rf.txt") == "eins")
        #expect(try names().allSatisfy { !$0.hasPrefix(".cove-partial") })

        // Undo moves the new folder to the Trash, the archive stays.
        #expect(files.reverse(out.steps).failures.isEmpty)
        #expect(try !names().contains("Übung 2") && names().contains("Übung.zip"))
    }

    @Test func badArchivesLeaveNothingBehind() throws {
        defer { cleanUp() }
        let broken = try write("kaputt.zip", "das ist kein Archiv")
        #expect(files.extract([broken]).failures.count == 1)
        #expect(files.compress([root.appending(path: "gibt es nicht")], in: root, named: "x").failures.count == 1)
        let stop = FileOperations.Cancellation()
        stop.cancel()
        #expect(files.extract([broken], cancellation: stop).wasCancelled)
        #expect(try names() == ["kaputt.zip"])
    }

    @Test func unpackedFilesStayInQuarantine() throws {
        defer { cleanUp() }
        let file = try write("a.txt", "a"), zip = try #require(files.compress([file], in: root, named: "a").results.first)
        let mark = "0083;00000000;Safari;"
        #expect(setxattr(zip.path, "com.apple.quarantine", mark, mark.utf8.count, 0, 0) == 0)
        let out = try #require(files.extract([zip]).results.first)
        #expect(getxattr(out.path, "com.apple.quarantine", nil, 0, 0, 0) > 0)
    }

    @Test func knowsArchives() {
        for name in ["a.zip", "a.ZIP", "a.tar.gz", "a.tgz", "a.7z", "a.rar"] { #expect(FileOperations.isArchive(URL(filePath: "/x/" + name)), "\(name)") }
        for name in ["a.gz", "a.txt", "zip", "a.docx"] { #expect(!FileOperations.isArchive(URL(filePath: "/x/" + name)), "\(name)") }
    }

    @Test func tagsAreFindersOwn() throws {
        defer { cleanUp() }
        let file = try write("a.txt", "a"), red = Tag("Rot", .red), own = Tag("Steuer 2026", .blue)
        let outcome = files.change([file]) { _ in .tags([own, red]) }
        #expect(Tag.of(file) == [own, red])
        // macOS reads them too, and the color for older programs.
        let values = try URL(filePath: file.path).resourceValues(forKeys: [.tagNamesKey, .labelNumberKey])
        #expect(values.tagNames == ["Steuer 2026", "Rot"] && values.labelNumber == 6)
        // The same again is no change.
        #expect(files.change([file]) { _ in .tags([own, red]) }.steps.isEmpty)
        // Undo, and redo.
        let undone = files.reverse(outcome.steps)
        #expect(Tag.of(file).isEmpty && read("a.txt") == "a")
        #expect(getxattr(file.path, "com.apple.FinderInfo", nil, 0, 0, 0) < 0)
        _ = files.reverse(undone.steps)
        #expect(Tag.of(file) == [own, red])
        let filter = NameMatch.filter("rot", tags: ["Rot"])
        #expect(filter("a.txt", file) && !NameMatch.filter("ro", tags: ["Rot"])("a.txt", file))
    }

    @Test func permissionsAndLock() throws {
        defer { cleanUp() }
        let file = try write("a.txt", "a")
        chmod(file.path, 0o644)
        var facts = try #require(FileFacts(file))
        #expect(facts.isMine && facts.access(.owner) == .readWrite && facts.access(.everyone) == .read && !facts.isLocked)
        let withoutOthers = FileFacts.mode(facts.mode, giving: .none, to: .everyone, isFolder: false)
        let changed = files.change([file]) { _ in .mode(withoutOthers) }
        facts = try #require(FileFacts(file))
        #expect(facts.mode == 0o640)
        #expect(FileFacts.mode(0o700, giving: .read, to: .group, isFolder: true) == 0o750)
        _ = files.reverse(changed.steps)
        #expect(FileFacts(file)?.mode == 0o644)

        let locked = files.change([file]) { _ in .locked(true) }
        #expect(FileFacts(file)?.isLocked == true && files.rename(file, to: "b.txt").failures.count == 1)
        _ = files.reverse(locked.steps)
        #expect(FileFacts(file)?.isLocked == false)
    }

    @Test func pausingHoldsTheWork() async throws {
        let stop = FileOperations.Cancellation()
        stop.isPaused = true
        let done = Flag()
        Thread.detachNewThread { _ = stop.waitOrStop(); done.set() }
        try await Task.sleep(for: .milliseconds(150))
        #expect(!done.isSet)
        stop.isPaused = false
        for _ in 0..<100 where !done.isSet { try await Task.sleep(for: .milliseconds(10)) }
        #expect(done.isSet)
        // Cancelling ends a pause as well.
        stop.isPaused = true
        stop.cancel()
        #expect(stop.waitOrStop() && !stop.isPaused)
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }
}
