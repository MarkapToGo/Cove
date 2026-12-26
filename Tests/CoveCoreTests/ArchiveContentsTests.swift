import Foundation
import Testing
@testable import CoveCore

/// Looking into archives, and taking single files out.
struct ArchiveContentsTests {
    private let root = URL(filePath: DirectoryReader.canonicalPath(FileManager.default.temporaryDirectory)).appending(path: "CoveInside-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func write(_ path: String, _ text: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @Test(arguments: ["zip", "tar", "tgz", "7z"]) func looksInsideAndTakesOut(ending: String) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let odd = "a [1]* #?\\ü.txt"
        try write("Reise/\(odd)", "eins")
        try write("Reise/a 1 #x ü.txt", "falsch")
        try write("Reise/Bilder/Grüße 日本.txt", "zwei!")
        try write("-rf", "drei")
        let archive = root.appending(path: "x." + ending), process = Process()
        process.executableURL = URL(filePath: "/usr/bin/bsdtar")
        process.arguments = ["--format", ending == "tgz" ? "ustar" : ending == "tar" ? "pax" : ending == "7z" ? "7zip" : ending, "-cf", archive.path] + (ending == "tgz" ? ["-z"] : []) + ["-C", root.path, "--", "./-rf", "Reise"]
        process.environment = ["LC_ALL": "en_US.UTF-8"]
        try process.run(); process.waitUntilExit()

        let items = try FileOperations.contents(of: archive)
        #expect(items.map(\.name) == ["Reise", "-rf"], "folders first")
        let trip = try #require(items.first)
        #expect(trip.isFolder && trip.size == 15 && Set(trip.children.map(\.name)) == ["Bilder", odd, "a 1 #x ü.txt"])
        #expect(trip.children.first?.children.first?.size == 5 && trip.children.last?.date != nil)

        let paths = ["Reise/" + odd, "Reise/Bilder", "-rf"]
        let files = try FileOperations.takeOut(paths, from: archive)
        #expect(try String(contentsOf: files[0], encoding: .utf8) == "eins")
        #expect(try String(contentsOf: files[1].appending(path: "Grüße 日本.txt"), encoding: .utf8) == "zwei!")
        #expect(try String(contentsOf: files[2], encoding: .utf8) == "drei")
        let folder = files[2].deletingLastPathComponent()
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "Reise/a 1 #x ü.txt").path), "only what was asked for")

        // Dropped somewhere, it never replaces what is there.
        #expect(throws: (any Error).self) { try FileOperations.handOver(files[2], to: root.appending(path: "Reise")) }
        try FileOperations.handOver(files[2], to: root.appending(path: "neu"))
        FileOperations.discardTemporaryFolder(folder)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        FileOperations.discardTemporaryFolder(root)
        #expect(FileManager.default.fileExists(atPath: root.path), "only temporary folders of Cove are cleared")

        let looked = try FileOperations.takeOut(["-rf"], from: archive, forLooking: true)[0]
        #expect(!FileManager.default.isWritableFile(atPath: looked.path))
        FileOperations.discardTemporaryFolder(looked.deletingLastPathComponent())
    }

    @Test func notesOfFinderAreLeftOut() {
        let list = "#mtree\n./a time=1.5 type=dir\n./a/._x time=1.0 type=file size=9\n./__MACOSX/a/._x type=file size=9\nb/c/d\\040e.txt type=file size=3\n"
        let items = ArchiveItem.tree(fromList: list)
        #expect(items.map(\.path) == ["a", "b"] && items[0].children.isEmpty)
        #expect(items[1].children[0].children[0].path == "b/c/d e.txt" && items[1].size == 3)
    }

    @Test func whatIsNoArchiveFails() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("x.zip", "das ist kein Archiv")
        #expect(throws: (any Error).self) { try FileOperations.contents(of: root.appending(path: "x.zip")) }
    }
}
