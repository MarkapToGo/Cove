import Foundation
import Testing
@testable import CoveCore

struct TextFileTests {
    private let root: URL

    init() throws {
        root = URL(filePath: DirectoryReader.canonicalPath(FileManager.default.temporaryDirectory)).appending(path: "CoveText-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func write(_ name: String, _ data: Data) throws -> URL {
        let url = root.appending(path: name)
        try data.write(to: url)
        return url
    }
    private func cleanUp() { try? FileManager.default.removeItem(at: root) }

    @Test func comesOutAsItWentIn() throws {
        let samples: [Data] = [
            Data(), Data("Grüße\n".utf8), Data([0xEF, 0xBB, 0xBF]) + Data("mit Marke\r\nzwei\r\n".utf8), Data("a\r\nb\nc\r".utf8),
            Data([0xFF, 0xFE]) + "Fenster\r\n".data(using: .utf16LittleEndian)!, Data([0x47, 0x72, 0xFC, 0xDF, 0x65]),
        ]
        for data in samples {
            var file = try TextFile(data)
            #expect(file.data() == data)
        }
        var windows = try TextFile(Data("a\r\nb".utf8))
        #expect(windows.text == "a\nb" && windows.hasWindowsLines)
        windows.text = "a\nneu\nb"
        #expect(windows.data() == Data("a\r\nneu\r\nb".utf8))
        windows.text = "a\r\nb\nc"
        #expect(windows.data() == Data("a\r\nb\r\nc".utf8), "pasted line ends are not doubled")
        // A sign the old encoding lacks.
        var old = try TextFile(Data([0x47, 0xFC]))
        old.text += "日"
        #expect(old.data() == Data("Gü日".utf8))
        #expect(throws: TextFile.Problem.notText) { try TextFile(Data([1, 0, 2])) }
        #expect(throws: TextFile.Problem.tooLarge) { try TextFile(Data(count: TextFile.largest + 1)) }
    }

    @Test func knowsWhatIsText() throws {
        defer { cleanUp() }
        let text = Data("PORT=1 ü\n".utf8), other = Data([0, 1, 2, 3])
        for name in ["a.txt", "a.md", "a.swift", "a.json", "Makefile", ".env", "a.unbekannt", "a.ts", "a.log"] { #expect(TextFile.opensAsText(try write(name, text)), "\(name)") }
        for name in ["a.rtf", "a.html", "a.command", "a.csv"] { #expect(!TextFile.opensAsText(try write(name, text)), "\(name)") }
        for name in ["b", "b.ts", "b.unbekannt", "b.png"] { #expect(!TextFile.opensAsText(try write(name, other)), "\(name)") }
        #expect(!TextFile.isText(root))
    }

    @Test func savingKeepsTheFile() throws {
        defer { cleanUp() }
        let files = FileOperations(), url = try write("a.txt", Data("alt".utf8)), red = Tag("Rot", .red)
        _ = files.change([url]) { _ in .tags([red]) }
        chmod(url.path, 0o600)
        let born = FileFacts(url)?.created
        let link = root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        let first = TextFile.Stamp(url)
        let second = try files.save(Data("neuer".utf8), to: link, unchangedSince: first)
        #expect(try String(contentsOf: url, encoding: .utf8) == "neuer" && Tag.of(url) == [red] && FileFacts(url)?.mode == 0o600)
        #expect(abs((FileFacts(url)?.created?.timeIntervalSince(born!) ?? 9)) < 0.01)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
        // Someone else was faster.
        #expect(throws: FileOperations.Problem.changedMeanwhile) { try files.save(Data("x".utf8), to: url, unchangedSince: first) }
        #expect(try String(contentsOf: url, encoding: .utf8) == "neuer")
        #expect(second == TextFile.Stamp(url))
        // Not allowed stays not allowed.
        chmod(url.path, 0o400)
        #expect(throws: (any Error).self) { try files.save(Data("x".utf8), to: url, unchangedSince: second) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["a.txt", "link"])
        // Gone: only as a new file, and never over one that came back.
        let new = root.appending(path: "neu.txt")
        #expect(throws: FileOperations.Problem.changedMeanwhile) { try files.save(Data(), to: new, unchangedSince: second) }
        _ = try files.save(Data("da".utf8), to: new, unchangedSince: nil)
        #expect(throws: FileOperations.Problem.changedMeanwhile) { try files.save(Data(), to: new, unchangedSince: nil) }
    }

    @Test func shortKindNames() throws {
        defer { cleanUp() }
        for (name, kind) in ["a.txt": "Text", "a.log": "Text", "a.md": "Markdown", "a.docx": "Word", "a.json": "JSON", "a.pdf": "PDF"] {
            #expect(DirectoryReader.describe(try write(name, Data("x".utf8))) == kind)
        }
        let folder = root.appending(path: "Ordner.md")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(DirectoryReader.describe(folder) != "Markdown")
    }
}
