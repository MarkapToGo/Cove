import Foundation
import Testing
@testable import CoveCore

/// Zip files unpacked by Cove must look exactly like those unpacked by Apple's tool.
struct ZipTests {
    private let root = URL(filePath: DirectoryReader.canonicalPath(FileManager.default.temporaryDirectory)).appending(path: "CoveZip-\(UUID().uuidString)", directoryHint: .isDirectory)
    private func path(_ name: String) -> String { root.appending(path: name).path }

    private func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(filePath: tool); process.arguments = arguments; process.currentDirectoryURL = root
        process.standardError = FileHandle.nullDevice; process.standardOutput = FileHandle.nullDevice
        try process.run(); process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    /// Everything about each item that can be compared. Dates to two seconds, because that is all Apple's tool keeps.
    private func facts(_ folder: String) throws -> [String: String] {
        var facts: [String: String] = [:]
        for case let name as String in FileManager.default.enumerator(atPath: path(folder))! {
            let item = path(folder) + "/" + name
            var info = stat()
            #expect(lstat(item, &info) == 0)
            var list = [CChar](repeating: 0, count: 4096)
            let size = listxattr(item, &list, list.count, XATTR_NOFOLLOW)
            let names = size > 0 ? list[0..<size].split(separator: 0).map { String(decoding: $0.map(UInt8.init(bitPattern:)), as: UTF8.self) }.filter { $0 != "com.apple.provenance" }.sorted() : []
            let isLink = info.st_mode & S_IFMT == S_IFLNK, isFile = info.st_mode & S_IFMT == S_IFREG
            let content = isLink ? try FileManager.default.destinationOfSymbolicLink(atPath: item) : isFile ? "\(try Data(contentsOf: URL(filePath: item)).hashValue)" : "folder"
            facts[name] = "\(String(info.st_mode, radix: 8)) \(isLink ? 0 : (info.st_mtimespec.tv_sec + 1) / 2) \(names) \(content)"
        }
        return facts
    }

    @Test func looksLikeApplesOwn() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        try files.createDirectory(atPath: path("Übung/leer"), withIntermediateDirectories: true)
        try files.createDirectory(atPath: path("Übung/App.app/Contents"), withIntermediateDirectories: true)
        try Data("hallo".utf8).write(to: URL(filePath: path("Übung/Grüße 日本.txt")))
        try Data().write(to: URL(filePath: path("Übung/nichts")))
        try Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* $0 >> 7) }).write(to: URL(filePath: path("Übung/groß.bin")))
        try Data("#!/bin/sh\n".utf8).write(to: URL(filePath: path("Übung/App.app/Contents/run")))
        chmod(path("Übung/App.app/Contents/run"), 0o755)
        chmod(path("Übung/nichts"), 0o400)
        try files.createSymbolicLink(atPath: path("Übung/link"), withDestinationPath: "App.app/Contents")
        setxattr(path("Übung/Grüße 日本.txt"), "de.probe", "wert", 4, 0, 0)
        setxattr(path("Übung/App.app"), "de.ordner", "wert", 4, 0, 0)
        // Old dates everywhere, so that a date that was not restored always shows. All in winter: in summer Apple's tool can be off by an hour.
        let days = [("Übung/groß.bin", 100), ("Übung/leer", 110), ("Übung/Grüße 日本.txt", 120), ("Übung/nichts", 130), ("Übung/App.app/Contents/run", 140), ("Übung/App.app/Contents", 150), ("Übung/App.app", 160), ("Übung", 170)]
        for (item, day) in days { try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(day) * 86_400 + 1e9)], ofItemAtPath: path(item)) }

        try run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", "Übung", "finder.zip"])
        try run("/usr/bin/zip", ["-qry", "zip.zip", "Übung"])
        for name in ["finder", "zip"] {
            #expect(throws: Never.self) { _ = try ZipFile(root.appending(path: name + ".zip")) }
            try files.createDirectory(atPath: path("apple-" + name), withIntermediateDirectories: true)
            try run("/usr/bin/ditto", ["-x", "-k", name + ".zip", "apple-" + name])
            let folder = path("cove-" + name)
            try files.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try files.moveItem(atPath: path(name + ".zip"), toPath: folder + "/x.zip")
            #expect(FileOperations().extract([URL(filePath: folder + "/x.zip")]).failures.isEmpty)
            try files.removeItem(atPath: folder + "/x.zip")
            for (item, day) in days {
                let date = try #require(try files.attributesOfItem(atPath: folder + "/" + item)[.modificationDate] as? Date)
                #expect(abs(date.timeIntervalSince1970 - Double(day) * 86_400 - 1e9) <= 2, "\(name): \(item): \(date)")
            }
            // Apple's tool leaves the outermost folder at the time of unpacking, Cove does not.
            try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 170 * 86_400 + 1e9)], ofItemAtPath: path("apple-" + name + "/Übung"))
            let apple = try facts("apple-" + name), cove = try facts("cove-" + name)
            #expect(Set(apple.keys) == Set(cove.keys))
            for (item, fact) in apple { #expect(cove[item] == fact, "\(name): \(item): \(cove[item] ?? "-") statt \(fact)") }
        }
    }

    @Test func damagedOnesFailWhole() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appending(path: "a"), withIntermediateDirectories: true)
        for index in 0..<20 { try Data(repeating: UInt8(index), count: 50_000 + index).write(to: root.appending(path: "a/\(index)")) }
        try run("/usr/bin/zip", ["-qr0", "x.zip", "a"])
        let zip = root.appending(path: "x.zip")
        var bytes = try Data(contentsOf: zip)
        bytes[bytes.count / 2] ^= 0xff
        try bytes.write(to: zip)
        try FileManager.default.removeItem(at: root.appending(path: "a"))
        let result = FileOperations().extract([zip])
        #expect(result.failures.count == 1 && result.results.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["x.zip"])
    }

    @Test func namesStayInside() {
        for name in ["../x", "a/../../x", "/x", "a//b", "", "a\\b", "./a", ".."] { #expect(!ZipFile.isHarmless(name), "\(name)") }
        for name in ["a", "a/", "a/b..c", "...", "-rf"] { #expect(ZipFile.isHarmless(name), "\(name)") }
    }
}
