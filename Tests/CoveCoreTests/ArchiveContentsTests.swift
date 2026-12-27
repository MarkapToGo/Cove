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

    /// Some programs begin names with a slash. Those files can be taken out too, and land where they should.
    @Test func namesWithASlashInFront() throws {
        let root = try FileOperations.makeTemporaryFolder(), archive = root.appending(path: "x.tar"), process = Process()
        defer { FileOperations.discardTemporaryFolder(root) }
        for name in ["eins", "zwei"] { try Data(name.utf8).write(to: root.appending(path: name)) }
        let one = URL(filePath: DirectoryReader.canonicalPath(root)).appending(path: "eins").path
        process.executableURL = URL(filePath: "/usr/bin/bsdtar")
        process.arguments = ["-cPf", archive.path, "-C", root.path, one, "zwei"]
        try process.run(); process.waitUntilExit()
        let paths = [String(one.dropFirst()), "zwei"], first = try #require(paths[0].split(separator: "/").first)
        #expect(try FileOperations.contents(of: archive).map(\.name) == [String(first), "zwei"])
        let files = try FileOperations.takeOut(paths, from: archive), folder = files[1].deletingLastPathComponent()
        defer { FileOperations.discardTemporaryFolder(folder) }
        #expect(try files.map { try String(contentsOf: $0, encoding: .utf8) } == ["eins", "zwei"])
        #expect(files[0].path == folder.path + one)
        #expect(throws: FileOperations.Problem.archiveUnreadable) { try FileOperations.takeOut(["drei"], from: archive) }
    }

    @Test func notesOfFinderAreLeftOut() throws {
        let list = "#mtree\n./a time=1.5 type=dir\n./a/._x time=1.0 type=file size=9\n./__MACOSX/a/._x type=file size=9\nb/c/d\\040e.txt type=file size=3\n"
        let items = try ArchiveItem.tree(fromList: list)
        #expect(items.map(\.path) == ["a", "b"] && items[0].children.isEmpty)
        #expect(items[1].children[0].children[0].path == "b/c/d e.txt" && items[1].size == 3)
    }

    @Test func hugeSizesAreNoCrash() throws {
        let huge = "type=file size=9000000000000000000\n", items = try ArchiveItem.tree(fromList: "./d/a \(huge)./d/b \(huge)./c \(huge)")
        #expect(items.map(\.size) == [.max, 9_000_000_000_000_000_000] && ArchiveItem.total(items) == .max)
        #expect(ArchiveItem.total(items[1...].map(\.self)) == 9_000_000_000_000_000_000 && ArchiveItem.total([]) == 0)
    }

    @Test func endlessFoldersAreNoCrash() throws {
        func list(_ depth: Int) -> String { "./" + Array(repeating: "a", count: depth).joined(separator: "/") + " type=file size=1\n" }
        #expect(try ArchiveItem.tree(fromList: list(200)).count == 1)
        #expect(throws: FileOperations.Problem.archiveUnreadable) { try ArchiveItem.tree(fromList: list(30_000)) }
    }

    private func tar(_ name: String, _ inside: [String]) throws -> URL {
        let archive = root.appending(path: name), process = Process()
        process.executableURL = URL(filePath: "/usr/bin/bsdtar")
        process.arguments = ["-cf", archive.path, "-C", root.appending(path: "Quelle").path] + inside
        try process.run(); process.waitUntilExit()
        return archive
    }
    private func mode(_ path: String) -> mode_t { var info = stat(); return lstat(root.appending(path: path).path, &info) == 0 ? info.st_mode & 0o777 : 0 }

    @Test func lookingAtALinkLeavesTheFileAlone() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("mein.txt", "mein")
        chmod(root.appending(path: "mein.txt").path, 0o644)
        try FileManager.default.createDirectory(at: root.appending(path: "Quelle"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "Quelle/link.txt"), withDestinationURL: root.appending(path: "mein.txt"))
        let looked = try FileOperations.takeOut(["link.txt"], from: tar("x.tar", ["link.txt"]), forLooking: true)[0]
        FileOperations.discardTemporaryFolder(looked.deletingLastPathComponent())
        #expect(mode("mein.txt") == 0o644)
    }

    /// Read-only programs from the internet still count as such, and read-only folders come out.
    @Test func readOnlyThingsUnpack() throws {
        defer { chmod(root.appending(path: "Ordner").path, 0o755); try? FileManager.default.removeItem(at: root) }
        try write("Quelle/Ordner/programm", "#!/bin/sh\n")
        try write("Quelle/Ordner/text", "x")
        let folder = root.appending(path: "Quelle/Ordner").path
        chmod(folder + "/programm", 0o555); chmod(folder, 0o555)
        let archive = try tar("x.tar", ["Ordner"])
        chmod(folder, 0o755)
        let mark = "0081;00000000;Probe;"
        setxattr(archive.path, "com.apple.quarantine", mark, mark.utf8.count, 0, 0)
        let result = FileOperations().extract([archive])
        #expect(result.failures.isEmpty && result.results.map(\.lastPathComponent) == ["Ordner"], "\(result.failures)")
        #expect(mode("Ordner") == 0o555 && mode("Ordner/programm") == 0o555, "permissions stay")
        for name in ["Ordner", "Ordner/programm", "Ordner/text"] { #expect(getxattr(root.appending(path: name).path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) > 0, "\(name)") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["Ordner", "Quelle", "x.tar"])
    }

    /// Locked files, closed folders and Apple's "can't be deleted" rule in Cove's own leftovers.
    @Test func leftoversAlwaysGo() throws {
        let folder = try FileOperations.makeTemporaryFolder(), inside = folder.appending(path: "zu/tief"), name = "gesperrt-\(UUID().uuidString)", files = FileManager.default
        try files.createDirectory(at: inside, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: inside.appending(path: name))
        try files.setAttributes([.immutable: true], ofItemAtPath: inside.appending(path: name).path)
        let process = Process()
        process.executableURL = URL(filePath: "/bin/chmod")
        process.arguments = ["+a", "everyone deny delete", inside.path]
        try process.run(); process.waitUntilExit()
        chmod(inside.path, 0o555); chmod(folder.appending(path: "zu").path, 0o500)
        FileOperations.discardTemporaryFolder(folder)
        let left = files.enumerator(atPath: folder.deletingLastPathComponent().path)?.compactMap { $0 as? String }.filter { $0.hasSuffix(name) }
        #expect(left == [])
    }

    @Test func whatIsNoArchiveFails() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("x.zip", "das ist kein Archiv")
        #expect(throws: (any Error).self) { try FileOperations.contents(of: root.appending(path: "x.zip")) }
    }
}
