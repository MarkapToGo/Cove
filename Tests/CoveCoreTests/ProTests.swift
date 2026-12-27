import Foundation
import Testing
@testable import CoveCore

struct ProTests {
    @Test func filtering() {
        let names = ["Rechnung März.pdf", "rechnung april.pdf", "Foto.jpg"]
        #expect(names.filter(NameMatch.filter("rech marz")) == ["Rechnung März.pdf"])
        #expect(names.filter(NameMatch.filter("PDF")).count == 2)
        #expect(names.filter(NameMatch.filter("  ")).count == 3)
        #expect(names.filter(NameMatch.filter("xyz")).isEmpty)
    }

    @Test func jumpingPrefersTheBestFit() throws {
        func best(_ query: String, _ names: [String]) -> String? {
            names.compactMap { name in NameMatch.score(query, name).map { (name, $0) } }.max { $0.1 < $1.1 }?.0
        }
        #expect(best("down", ["Markdown", "Downloads", "Slow Down"]) == "Downloads")
        #expect(best("dwn", ["Pictures", "Downloads"]) == "Downloads")
        #expect(best("neuer ord", ["Neuer Tab", "Neuer Ordner"]) == "Neuer Ordner")
        #expect(NameMatch.score("xq", "Downloads") == nil)
        #expect(NameMatch.score("steam", "Sortieren nach: Name") == nil, "letters scattered over several words are no match")
        #expect(best("zb", ["Als Liste", "Zwei Bereiche"]) == "Zwei Bereiche")
        #expect(try #require(NameMatch.score("musik", "Musik")) == 1000)
    }

    @Test func newNames() {
        let items = [(name: "IMG_1.jpg", isFolder: false), (name: "IMG_2.JPG", isFolder: false), (name: "img v1.2", isFolder: true), (name: ".profile", isFolder: false)]
        #expect(BatchRename.replace("img", with: "Bild").newNames(for: items) == ["Bild_1.jpg", "Bild_2.JPG", "Bild v1.2", ".profile"])
        #expect(BatchRename.replace("jpg", with: "png").newNames(for: items)[0] == "IMG_1.jpg", "the ending is safe")
        #expect(BatchRename.replace("", with: "x").newNames(for: items) == items.map(\.name))
        #expect(BatchRename.add(before: "a ", after: " z").newNames(for: items)[0] == "a IMG_1 z.jpg")
        for start in [Int.max, Int.min] { #expect(Set(BatchRename.number(name: "x", start: start).newNames(for: items)).count == items.count) }
        #expect(BatchRename.number(name: "x", start: .min).newNames(for: []).isEmpty)
        #expect(BatchRename.number(name: "Urlaub", start: 8).newNames(for: items) == ["Urlaub 08.jpg", "Urlaub 09.JPG", "Urlaub 10", "Urlaub 11"])
    }

    @Test func renamesSwapsAndChainsAndUndoes() throws {
        let bench = try Workbench()
        let urls = try ["a", "b", "c", "d"].map { try bench.file("\($0).txt", $0) }
        let before = bench.snapshot()
        // a and b swap, c takes d's name, d changes only its case.
        let outcome = bench.ops.rename([(urls[0], "b.txt"), (urls[1], "a.txt"), (urls[2], "d.txt"), (urls[3], "e.txt")])
        #expect(outcome.failures.isEmpty)
        #expect(bench.snapshot() == ["a.txt": "file:b", "b.txt": "file:a", "d.txt": "file:c", "e.txt": "file:d"])
        #expect(outcome.results.map(\.lastPathComponent) == ["b.txt", "a.txt", "d.txt", "e.txt"])
        let undone = bench.ops.reverse(outcome.steps)
        #expect(undone.failures.isEmpty && bench.snapshot() == before)
        let upper = bench.ops.rename([(urls[0], "A.txt"), (urls[1], "B.txt")])
        #expect(upper.failures.isEmpty)
        #expect(Set(bench.snapshot().keys) == ["A.txt", "B.txt", "c.txt", "d.txt"])
    }

    @Test func renamesAllOrNothing() throws {
        let bench = try Workbench()
        let a = try bench.file("a.txt", "a"), b = try bench.file("b.txt", "b")
        try bench.file("besetzt.txt", "x")
        let missing = bench.root.appending(path: "weg.txt")
        let before = bench.snapshot()
        for changes in [
            [(a, "neu.txt"), (b, "besetzt.txt")], [(a, "gleich.txt"), (b, "Gleich.txt")], [(a, "neu.txt"), (b, "")],
            [(a, "neu.txt"), (missing, "auch.txt")],
        ] as [[(url: URL, name: String)]] {
            let outcome = bench.ops.rename(changes)
            #expect(!outcome.failures.isEmpty && outcome.steps.isEmpty && outcome.results.isEmpty)
            #expect(bench.snapshot() == before)
        }
    }

    @Test func folderSizes() throws {
        let bench = try Workbench()
        try bench.file("Ordner/a", String(repeating: "x", count: 1000))
        try bench.file("Ordner/tief/b", String(repeating: "x", count: 500))
        let folder = bench.root.appending(path: "Ordner")
        try FileManager.default.linkItem(at: folder.appending(path: "a"), to: folder.appending(path: "zweiter Name"))
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "schleife"), withDestinationURL: folder)
        let locked = try bench.folder("Ordner/zu")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(FolderSize.measure(folder, cancellation: .init()) == FolderSize(bytes: 1500, unreadable: 1))
        let stopped = FileOperations.Cancellation()
        stopped.cancel()
        #expect(FolderSize.measure(folder, cancellation: stopped) == nil)
    }

    @Test func searchesSubfolders() throws {
        let bench = try Workbench()
        for path in ["Foto a.png", "Eins/foto b.png", "Eins/Zwei/Foto c.png", "Eins/Text.txt", ".geheim/foto d.png", "Spiel.app/foto e.png"] { try bench.file(path, "x") }
        final class Box: @unchecked Sendable { var names: [String] = [] }
        func search(hidden: Bool, limit: Int = 100, stop: FileOperations.Cancellation = .init()) -> [String] {
            let box = Box()
            FolderSearch.find(in: bench.root, includeHidden: hidden, limit: limit, cancellation: stop, matches: { name, _ in NameMatch.filter("foto")(name) }) { box.names += $0.map(\.item.name) }
            return box.names.sorted()
        }
        #expect(search(hidden: false) == ["Foto a.png", "Foto c.png", "foto b.png"])
        #expect(search(hidden: true).contains("foto d.png"))
        #expect(search(hidden: false, limit: 1).count == 1)
        let stopped = FileOperations.Cancellation()
        stopped.cancel()
        #expect(search(hidden: false, stop: stopped).isEmpty)
    }

    @Test func sortsFoldersByMeasuredSize() throws {
        let bench = try Workbench()
        try bench.file("klein/x", "x")
        try bench.file("gross/x", "x")
        try bench.file("mittel.txt", String(repeating: "x", count: 50))
        let items = try DirectoryReader.read(bench.root).filter { $0.name != "trash" }
        let sizes = Dictionary(uniqueKeysWithValues: items.filter(\.isFolder).map { ($0.url.path, Int64($0.name == "gross" ? 900 : 1)) })
        let names = ListOrder(.size, ascending: false).sorted(items, measured: sizes).map(\.name)
        #expect(names.filter { ["klein", "gross", "mittel.txt"].contains($0) } == ["gross", "mittel.txt", "klein"])
    }
}
