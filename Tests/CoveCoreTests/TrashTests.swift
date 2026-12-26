import Foundation
import Testing
@testable import CoveCore

struct TrashTests {
    /// The same layout macOS writes: a table of blocks, one tree, one leaf.
    private func records(_ entries: [(name: String, what: String, value: String)]) -> Data {
        func number(_ value: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8(value >> $0 & 255) } }
        func text(_ value: String) -> [UInt8] { number(value.utf16.count) + value.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 255)] } }
        var leaf = number(0) + number(entries.count)
        for entry in entries { leaf += text(entry.name) + Array(entry.what.utf8) + Array("ustr".utf8) + text(entry.value) }
        var file = [UInt8](repeating: 0, count: 0x3000)
        func put(_ bytes: [UInt8], _ at: Int) { file.replaceSubrange(at..<at + bytes.count, with: bytes) }
        put(number(1) + Array("Bud1".utf8) + number(0x800), 0)
        // Blocks: 1 is the tree's head at 0x40, 2 the leaf at 0x1000. The low bits hold the size.
        put(number(3) + number(0) + number(0x80B) + number(0x45) + number(0x100C), 0x804)
        put(number(1) + [4] + Array("DSDB".utf8) + number(1), 0x804 + 8 + 1024)
        put(number(2), 0x44)
        put(leaf, 0x1004)
        return Data(file)
    }

    @Test func readsWhereThingsWere() throws {
        let data = records([
            ("a 2.txt", "ptbL", "Users/x/Ordner Ü/"), ("a 2.txt", "ptbN", "a.txt"),
            ("oben", "ptbL", ""), ("nur Name", "ptbN", "x"),
        ])
        let places = PutBackRecords.read(data)
        #expect(places["a 2.txt"] == .init(folder: "Users/x/Ordner Ü/", name: "a.txt"))
        #expect(places["oben"]?.folder == "/")
        #expect(places["nur Name"] == nil)

        // Broken files give less or nothing, but never a crash or an endless loop.
        #expect(PutBackRecords.read(Data()).isEmpty)
        for length in stride(from: 0, to: data.count, by: 97) { _ = PutBackRecords.read(data.prefix(length)) }
        var random = SystemRandomNumberGenerator()
        for _ in 0..<2000 {
            var broken = data
            for _ in 0..<4 { broken[[0..<32, 0x40..<0x60, 0x800..<0x820, 0xC08..<0xC20, 0x1000..<0x10A0].randomElement(using: &random)!.randomElement(using: &random)!] = .random(in: 0...255, using: &random) }
            _ = PutBackRecords.read(broken)
        }
    }

    @Test func listsTheTrashAndTrustsOnlyFittingNotes() throws {
        let bench = try Workbench()
        let trash = bench.root.appending(path: "T", directoryHint: .isDirectory)
        let known = try bench.file("T/bekannt.txt", "1"), other = try bench.file("T/anders.txt", "2"), found = try bench.file("T/b 2.txt", "3")
        try records([("b 2.txt", "ptbL", "alt/"), ("b 2.txt", "ptbN", "b.txt")]).write(to: trash.appending(path: ".DS_Store"))
        let from = bench.root.appending(path: "Quelle/bekannt.txt")
        let notes = [
            known.path: TrashNote(original: from, deleted: .now, file: try #require(TrashNote.number(of: known))),
            // Noted for a file that is not in the Trash anymore. Another one has its name now.
            other.path: TrashNote(original: from, deleted: .now, file: 1),
        ]
        let (items, isBlocked) = TrashFolder.read([TrashFolder(folder: trash, disk: bench.root)], notes: notes)
        #expect(!isBlocked && items.count == 3)
        func item(_ url: URL) -> TrashedItem? { items.first { $0.url.lastPathComponent == url.lastPathComponent } }
        #expect(item(known)?.original == from)
        #expect(item(other)?.original == nil)
        #expect(item(found)?.original?.path == bench.root.path + "/alt/b.txt" && item(found)?.name == "b.txt")

        // A closed Trash still shows what Cove noted.
        chmod(trash.path, 0o300)
        defer { chmod(trash.path, 0o700) }
        let closed = TrashFolder.read([TrashFolder(folder: trash, disk: bench.root)], notes: notes)
        #expect(closed.isBlocked && closed.items.map(\.name) == ["bekannt.txt"])
        #expect(TrashFolder.read([TrashFolder(folder: bench.root.appending(path: "fehlt"), disk: bench.root)], notes: [:]).isBlocked == false)
    }

    @Test func putsBackWithoutReplacing() throws {
        let bench = try Workbench()
        let one = try bench.file("tief/drin/eins.txt", "eins"), two = try bench.file("zwei.txt", "zwei")
        let trashed = bench.ops.moveToTrash([one, two]).steps.compactMap { step in if case .trashed(let from, let to) = step { (trash: to, original: from) } else { nil } }
        #expect(trashed.count == 2)
        try FileManager.default.removeItem(at: bench.root.appending(path: "tief"))
        try bench.file("zwei.txt", "neu")

        let first = bench.ops.putBack(trashed, renaming: false)
        #expect(bench.text("tief/drin/eins.txt") == "eins", "missing folders are made again")
        #expect(first.failures.count == 1 && bench.text("zwei.txt") == "neu", "nothing is replaced")
        #expect(FileManager.default.fileExists(atPath: trashed[1].trash.path), "it stays in the Trash")

        // Undo takes it back to the Trash, and the new folders with it.
        #expect(bench.ops.reverse(first.steps).failures.isEmpty)
        #expect(bench.text("tief/drin/eins.txt") == nil && FileManager.default.fileExists(atPath: trashed[0].trash.path))

        let second = bench.ops.putBack([trashed[1]], renaming: true)
        #expect(second.failures.isEmpty && bench.text("zwei.txt") == "neu")
        #expect(second.results.first.flatMap { try? String(contentsOf: $0, encoding: .utf8) } == "zwei")
    }

    /// What macOS itself writes, on a throwaway disk from scripts/test-other-disks.sh. Enough files for a tree with several levels.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["COVE_OTHER_DISK"] != nil))
    func betweenDisksTrashRemembersPlaces() async throws {
        let disk = URL(filePath: ProcessInfo.processInfo.environment["COVE_OTHER_DISK"]!, directoryHint: .isDirectory)
        var expected = Set<String>()
        for number in 0..<150 {
            let folder = disk.appending(path: "Ordner Ü \(number % 7)/tief", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: "Datei ö \(number / 7).txt")
            try Data("\(number)".utf8).write(to: file)
            expected.insert(file.path.precomposedStringWithCanonicalMapping)
            try FileManager.default.trashItem(at: file, resultingItemURL: nil)
        }
        let trash = try #require(TrashFolder.all(disks: [disk]).last)
        // macOS writes the places down a moment later.
        var items = TrashFolder.read([trash], notes: [:]).items
        for _ in 0..<100 where items.contains(where: { $0.original == nil }) {
            try await Task.sleep(for: .milliseconds(100))
            items = TrashFolder.read([trash], notes: [:]).items
        }
        #expect(items.count == 150)
        #expect(Set(items.compactMap { $0.original?.path.precomposedStringWithCanonicalMapping }) == expected)
        let result = FileOperations().putBack(items.compactMap { item in item.original.map { (trash: item.url, original: $0) } }, renaming: false)
        #expect(result.failures.isEmpty && result.results.count == 150)
        #expect(TrashFolder.read([trash], notes: [:]).items.isEmpty)
    }
}

struct CodeColorTests {
    private func parts(_ name: String, _ code: String) throws -> [String] {
        let language = try #require(CodeLanguage.named(name))
        return language.tokens(in: code).map { "\($0.part):\((code as NSString).substring(with: $0.range))" }
    }

    @Test func findsThePartsOfCode() throws {
        #expect(try parts("swift", "let name = \"a \\\" b\" // ja\nfoo(1.5, View)") == ["keyword:let", "string:\"a \\\" b\"", "comment:// ja", "number:1.5", "type:View"])
        #expect(try parts("swift", "/* zwei\nZeilen */ @main struct") == ["comment:/* zwei\nZeilen */", "keyword:@main", "keyword:struct"])
        #expect(try parts("py", "x = '''a\nb''' # c\ndef f(): return None") == ["string:'''a\nb'''", "comment:# c", "keyword:def", "keyword:return", "keyword:None"])
        #expect(try parts("json", "{\"a-b\": \"c\", \"n\": -12, \"t\": true}") == ["key:\"a-b\"", "string:\"c\"", "key:\"n\"", "number:12", "key:\"t\"", "keyword:true"])
        #expect(try parts("html", "<!-- x --><a href=\"y\">let</a>") == ["comment:<!-- x -->", "keyword:<a", "key:href", "string:\"y\"", "keyword:>", "keyword:</a", "keyword:>"])
        #expect(try parts("sh", "echo $# 'it' # Ende") == ["keyword:echo", "string:'it'", "comment:# Ende"])
        #expect(try parts("css", "a { font-size: 12px; } /* x */") == ["key:font-size", "number:12px", "comment:/* x */"])
        #expect(try parts("md", "# Titel\nText `code`\n```\nlet\n```\nnach").count == 3)
        // An open quote ends with its line, so one typo doesn't color everything below.
        #expect(try parts("js", "a = 'x\nlet") == ["string:'x", "keyword:let"])
        #expect(CodeLanguage.of(URL(filePath: "/x/notiz.txt")) == nil)
        #expect(CodeLanguage.of(URL(filePath: "/x/skript"), firstLine: "#!/usr/bin/env python3") != nil)
    }

    @Test func survivesAnyTextAndStaysInOrder() throws {
        let pieces = ["\"", "'", "`", "/*", "*/", "//", "#", "\\", "\n", " ", "<", ">", "<!--", "```", "let", "Ü", "👩‍💻", "1.", ":", "=", "-", "@", "\"\"\""]
        for name in ["swift", "py", "json", "yaml", "html", "md", "css", "sh", "js", "rs", "sql", "toml"] {
            let language = try #require(CodeLanguage.named(name))
            for _ in 0..<300 {
                let code = (0..<Int.random(in: 0...30)).map { _ in pieces.randomElement()! }.joined()
                var end = 0
                for token in language.tokens(in: code) {
                    #expect(token.range.location >= end && token.range.length > 0, "\(name): \(code)")
                    end = NSMaxRange(token.range)
                }
                #expect(end <= code.utf16.count)
            }
        }
    }

    @Test func isFastEnoughForTyping() throws {
        let code = String(repeating: "func name(_ value: Int) -> String { return \"text \\(value)\" } // note 123\n", count: 5000)
        let language = try #require(CodeLanguage.named("swift")), start = ContinuousClock.now
        #expect(language.tokens(in: code).count == 5000 * 6)
        let time = ContinuousClock.now - start
        print("colors for \(code.utf16.count) characters: \(time)")
        #expect(time < .seconds(3))
    }
}
