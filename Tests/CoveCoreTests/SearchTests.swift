import Foundation
import Testing
@testable import CoveCore

struct SearchTests {
    private final class Box: @unchecked Sendable { var all: [FolderSearch.Found] = [] }
    private func search(_ root: URL, _ words: String, inside: Bool = true, isDeep: Bool = true, rules: SearchRules = SearchRules()) -> [String] {
        let box = Box()
        FolderSearch.find(in: root, isDeep: isDeep, includeHidden: false, rules: rules, inside: inside ? TextSearch(words) : nil, cancellation: .init(), matches: { name, _ in NameMatch.filter(words)(name) }) { box.all += $0 }
        return box.all.map { $0.item.name + ($0.lines.isEmpty ? "" : " " + $0.lines.map { String($0.line) }.joined(separator: ",")) }.sorted()
    }

    @Test func looksInsideFiles() throws {
        let bench = try Workbench()
        try bench.file("server.properties", "motd=Hallo\r\nSpawn-Protection=16\r\n# spawn-protection spawn-protection\r\n")
        try bench.file("config/a.toml", "x = 1\nspawn-protection = 2")
        try bench.file("config/spawn-protection.txt", "nichts")
        try bench.file("Spiel.app/b.txt", "spawn-protection")
        try bench.file(".geheim", "spawn-protection")
        try Data([0, 1, 2] + Array("spawn-protection".utf8)).write(to: bench.root.appending(path: "bild.dat"))
        #expect(search(bench.root, "spawn-protection") == ["a.toml 2", "server.properties 2,3", "spawn-protection.txt"])
        #expect(search(bench.root, "spawn-protection", inside: false) == ["spawn-protection.txt"])
        #expect(search(bench.root, "spawn-protection", isDeep: false) == ["server.properties 2,3"])
        #expect(search(bench.root, "gibt es nicht").isEmpty && TextSearch("  ") == nil)
    }

    @Test func tellsTheLines() throws {
        func hits(_ text: String, _ words: String, _ encoding: String.Encoding = .utf8) -> [TextSearch.Hit] { TextSearch(words)!.hits(in: text.data(using: encoding)!).lines }
        #expect(hits("eins\n  Zwei = 2\ndrei zwei", "zwei") == [.init(line: 2, text: "Zwei = 2"), .init(line: 3, text: "drei zwei")])
        #expect(hits("a\r\nb\r\nGröße: 1", "GRÖSSE").map(\.line) == [3] && hits("a\r\nb\r\nGröße: 1", "größe").map(\.line) == [3] && hits("a\nÄPFEL", "äpfel", .windowsCP1252).map(\.line) == [2])
        #expect(hits("a\rb\rc", "c").map(\.line) == [3], "very old line ends")
        var wide = Data([0xFF, 0xFE]); wide.append("eins\nzwei".data(using: .utf16LittleEndian)!)
        #expect(TextSearch("zwei")!.hits(in: wide).lines.map(\.line) == [2])
        let long = String(repeating: "ä", count: 5000) + "Ziel" + String(repeating: "ö", count: 5000), hit = try #require(hits(long, "ziel").first)
        #expect(hit.text.contains("Ziel") && hit.text.hasPrefix("…ä") && hit.text.hasSuffix("ö…") && hit.text.count < 300 && !hit.text.contains("\u{FFFD}"))
        let many = TextSearch("x")!.hits(in: Data(String(repeating: "x x\n", count: 500).utf8))
        #expect(many.lines.count == 20 && many.count == 500)
    }

    @Test func isFast() {
        let line = "Das hier ist eine ganz normale Zeile mit etwas Text darin und S und s.\n", data = Data(String(repeating: line, count: 280_000).utf8)
        let time = ContinuousClock().measure { #expect(TextSearch("spawn-protection")!.hits(in: data).count == 0) }
        #expect(time < .seconds(4), "20 MB, without optimizing: \(time)")
    }

    @Test func rules() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000), day = 86_400.0
        func item(_ name: String, _ size: Int64?, days: Double = 0, isFolder: Bool = false) -> FileItem {
            FileItem(url: URL(filePath: "/x/" + name, directoryHint: isFolder ? .isDirectory : .notDirectory), name: name, isFolder: isFolder, isSymbolicLink: false, isHidden: false, size: size, modified: now.addingTimeInterval(-days * day), kind: "")
        }
        func fits(_ rules: SearchRules, _ item: FileItem) -> Bool { rules.fits(item, now: now) }
        #expect(fits(.init(size: .over1GB), item("a.zip", 1_000_000_001)) && !fits(.init(size: .over1GB), item("a.zip", 1_000_000_000)) && !fits(.init(size: .over1GB), item("a", 9_000_000_000, isFolder: true)))
        #expect(fits(.init(size: .empty), item("a", 0)) && !fits(.init(size: .empty), item("a", nil)) && fits(.init(size: .small), item("a", 999_999)))
        #expect(fits(.init(age: .week), item("a", 1, days: 6.9)) && !fits(.init(age: .week), item("a", 1, days: 7.1)) && fits(.init(age: .older), item("a", 1, days: 366)) && !fits(.init(age: .older), item("a", 1, days: 364)))
        #expect(fits(.init(age: .today), item("a", 1)) && !fits(.init(age: .today), item("a", 1, days: 1.1)))
        let kinds: [(String, SearchRules.Kind?)] = [("a.png", .picture), ("a.HEIC", .picture), ("a.mp4", .video), ("a.mkv", .video), ("a.webm", .video), ("a.ogg", .audio), ("a.7z", .archive), ("a.jar", .archive), ("a.webp", .picture), ("a.svg", .picture), ("a.mp3", .audio), ("a.zip", .archive), ("a.dmg", .archive), ("a.pdf", .document), ("a.docx", .document), ("a.toml", .text), ("a.json5", .text), ("a.snbt", .text), ("a.txt", .text), ("a.swift", .text), ("a.app", .app), ("a.xyzabc", nil), ("a", nil)]
        for (name, kind) in kinds { #expect(SearchRules.kind(of: item(name, 1)) == kind, "\(name)") }
        #expect(SearchRules.kind(of: item("a.png", nil, isFolder: true)) == .folder && SearchRules().isEmpty && !SearchRules(kind: .app).isEmpty)

        let bench = try Workbench()
        try bench.file("a.toml", "wort"); try bench.file("b.png", "wort"); try bench.file("tief/c.toml", "")
        #expect(search(bench.root, "", inside: false, rules: .init(kind: .text)) == ["a.toml", "c.toml"] && search(bench.root, "wort", rules: .init(kind: .text)) == ["a.toml 1"] && search(bench.root, "", inside: false, rules: .init(kind: .text, size: .empty)) == ["c.toml"])
        let saved = SavedSearch(name: "Große", folder: "/x", words: "a", isDeep: true, isInside: false, rules: .init(size: .over1GB))
        #expect(try JSONDecoder().decode(SavedSearch.self, from: JSONEncoder().encode(saved)) == saved)
    }
}

struct CompareTests {
    /// Whether the rows hold every line of both texts once and in order.
    private func isWhole(_ it: LineCompare) -> Bool {
        it.rows.compactMap(\.left) == Array(it.left.indices) && it.rows.compactMap(\.right) == Array(it.right.indices)
            && it.rows.allSatisfy { row in
                switch row.state {
                case .same: it.left[row.left!] == it.right[row.right!]
                case .changed: row.left != nil && row.right != nil
                case .onlyLeft: row.left != nil && row.right == nil
                case .onlyRight: row.left == nil && row.right != nil
                }
            }
    }

    /// The chosen rows are always in order, and there is a gap exactly where some are missing.
    @Test func rowsAroundChanges() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<3000 {
            let a = (0..<Int.random(in: 0...14, using: &random)).map { _ in "abcd".randomElement(using: &random)! }, b = (0..<Int.random(in: 0...14, using: &random)).map { _ in "abcd".randomElement(using: &random)! }
            let it = LineCompare(a.map(String.init).joined(separator: "\n"), b.map(String.init).joined(separator: "\n")), space = Int.random(in: 0...4, using: &random)
            let near = it.rows.indices.filter { at in it.rows.indices.contains { it.rows[$0].state != .same && abs($0 - at) <= space } }
            var wanted: [Int?] = []
            for at in near { if at > (wanted.last.flatMap { $0 } ?? -1) + 1 { wanted.append(nil) }; wanted.append(at) }
            if let last = near.last, last < it.rows.count - 1 { wanted.append(nil) }
            #expect(it.around(space) == wanted)
        }
    }

    @Test func comparesLines() {
        let it = LineCompare("a\nb\nc\nd\n", "a\nB\nc\nneu\nd\n")
        #expect(it.rows.map(\.state) == [.same, .changed, .same, .onlyRight, .same] && it.changes == [1, 3] && isWhole(it))
        #expect(LineCompare("a\n{\n}\nb", "a\nb").rows.map(\.state) == [.same, .onlyLeft, .onlyLeft, .same])
        #expect(LineCompare("", "x\ny").rows.map(\.state) == [.onlyRight, .onlyRight] && LineCompare("", "").rows.isEmpty && LineCompare("a\r\nb", "a\nb").changes.isEmpty)
        let long = LineCompare((1...30).map(String.init).joined(separator: "\n"), (1...30).map { $0 == 10 || $0 == 25 ? "x" : String($0) }.joined(separator: "\n"))
        #expect(long.around(2) == [nil, 7, 8, 9, 10, 11, nil, 22, 23, 24, 25, 26, nil] && it.around(9) == [0, 1, 2, 3, 4] && LineCompare("a", "a").around().isEmpty)
        let (left, right) = LineCompare.difference("port = 25565", "port = 26565 # neu")
        #expect(left == NSRange(location: 8, length: 4) && right == NSRange(location: 8, length: 10))
        #expect(LineCompare.difference("aa", "aaa") == (NSRange(location: 2, length: 0), NSRange(location: 2, length: 1)))
    }

    @Test func holdsForRandomTexts() {
        var dice = SystemRandomNumberGenerator()
        for _ in 0..<600 {
            let kinds = Int.random(in: 2...40, using: &dice), a = (0..<Int.random(in: 0...40, using: &dice)).map { _ in String(Int.random(in: 0..<kinds, using: &dice)) }
            var b = a
            for _ in 0..<Int.random(in: 0...8, using: &dice) { if Bool.random(using: &dice), !b.isEmpty { b.remove(at: Int.random(in: b.indices, using: &dice)) } else { b.insert(String(Int.random(in: 0..<kinds, using: &dice)), at: Int.random(in: 0...b.count, using: &dice)) } }
            let it = LineCompare(a.joined(separator: "\n"), b.joined(separator: "\n"))
            #expect(isWhole(it), "\(a) \(b)")
            #expect((a == b) == it.changes.isEmpty)
        }
    }

    @Test func staysFastWithLongTexts() {
        let a = (0..<30_000).map { "Zeile \($0)" }, b = a.enumerated().compactMap { $0.offset % 97 == 0 ? nil : $0.offset % 89 == 0 ? "neu" : $0.element }, other = (0..<30_000).map { "ganz anders \($0 % 9)" }
        let time = ContinuousClock().measure {
            #expect(isWhole(LineCompare(a.joined(separator: "\n"), b.joined(separator: "\n"))))
            #expect(isWhole(LineCompare(a.joined(separator: "\n"), other.joined(separator: "\n"))))
        }
        #expect(time < .seconds(5), "\(time)")
    }

    @Test func comparesFolders() throws {
        let bench = try Workbench()
        for side in ["links", "rechts"] {
            try bench.file(side + "/gleich.txt", "gleich"); try bench.file(side + "/config/tief/anders.toml", side == "links" ? "a = 1" : "a = 2")
            try bench.file(side + "/config/groesse.txt", side); try bench.file(side + "/.DS_Store", side); try bench.file(side + "/.versteckt", side)
        }
        try bench.file("links/mods/alt.jar", "1"); try bench.file("links/mods/alt2.jar", "1"); try bench.file("rechts/config/neu.toml", "x")
        // The same name, once a folder and once a file.
        try bench.file("links/art", "x"); try bench.file("rechts/art/x", "x")
        // Two ways to write the same letter.
        try bench.file("links/\u{E4}.txt", "x"); try bench.file("rechts/a\u{308}.txt", "x")
        let left = bench.root.appending(path: "links"), right = bench.root.appending(path: "rechts")
        for (side, goal) in [(left, "gleich.txt"), (right, "config")] { try FileManager.default.createSymbolicLink(atPath: side.appending(path: "link").path, withDestinationPath: goal) }
        let it = try #require(FolderCompare(left, right, includeHidden: false, cancellation: .init()))
        func told(_ it: FolderCompare) -> [String: FolderCompare.State] { Dictionary(uniqueKeysWithValues: it.entries.map { ($0.path, $0.state) }) }
        #expect(told(it) == ["mods": .onlyLeft, "config/neu.toml": .onlyRight, "config/tief/anders.toml": .different, "config/groesse.txt": .different, "art": .different, "link": .different])
        #expect(it.same == 2 && it.refused == 0 && it.count(.different) == 4 && it.entries.first { $0.path == "mods" }?.isFolder == true)
        #expect(it.marks(onLeft: true) == ["mods": .onlyLeft, "config": .different, "config/tief": .different, "config/tief/anders.toml": .different, "config/groesse.txt": .different, "art": .different, "link": .different])
        #expect(it.marks(onLeft: false)["config/neu.toml"] == .onlyRight && it.marks(onLeft: false)["mods"] == nil)
        #expect(told(try #require(FolderCompare(left, right, includeHidden: true, cancellation: .init())))[".versteckt"] == .different)
        #expect(FolderCompare(left, left, includeHidden: true, cancellation: .init())?.entries.isEmpty == true)
        let stop = FileOperations.Cancellation(); stop.cancel()
        #expect(FolderCompare(left, right, includeHidden: false, cancellation: stop) == nil)
        #expect(FolderCompare(left, bench.root.appending(path: "fehlt"), includeHidden: false, cancellation: .init())?.refused == 1)
    }

    /// Folders and files that are only in the cloud are named, but neither opened nor read.
    @Test func leavesTheCloudAlone() throws {
        let bench = try Workbench()
        for side in ["links", "rechts"] { try bench.file(side + "/fern/a.txt", side); try bench.file(side + "/nah/a.txt", side); try bench.file(side + "/nah/wort.txt", "das wort") }
        let left = bench.root.appending(path: "links"), right = bench.root.appending(path: "rechts")
        var far = stat()
        #expect(lstat(right.appending(path: "fern").path, &far) == 0)
        let it = try #require(FolderCompare(left, right, includeHidden: false, cancellation: .init(), isAway: { $0.st_ino == far.st_ino }))
        #expect(it.entries.map(\.path) == ["fern", "nah/a.txt"] && it.entries[0].state == .unread && it.entries[0].isFolder && it.refused == 0 && it.count(.unread) == 1)

        // Searching inside: the name still counts where nothing may be read.
        func found(_ words: String) -> [String] {
            final class Found: @unchecked Sendable { var all: [FolderSearch.Found] = [] }
            let box = Found()
            FolderSearch.find(in: left, includeHidden: false, inside: TextSearch(words), mayRead: { !$0.path.contains("/nah/") }, cancellation: .init(), matches: { name, _ in NameMatch.filter(words)(name) }) { box.all += $0 }
            return box.all.map { "\($0.item.name) \($0.count)" }
        }
        #expect(found("wort") == ["wort.txt 0"] && found("links") == ["a.txt 1"])
    }

    /// The difference is only in the last byte of a file longer than one reading.
    @Test func readsToTheEnd() throws {
        let bench = try Workbench(), text = String(repeating: "x", count: 600_000)
        try bench.file("a/x", text + "1"); try bench.file("b/x", text + "2"); try bench.file("a/y", text); try bench.file("b/y", text)
        let it = try #require(FolderCompare(bench.root.appending(path: "a"), bench.root.appending(path: "b"), includeHidden: false, cancellation: .init()))
        #expect(it.entries.map(\.path) == ["x"] && it.same == 1)
    }
}
