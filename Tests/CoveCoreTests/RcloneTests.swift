import Foundation
@testable import CoveCore
import Testing

/// Cloud drives, with a folder on this Mac in the role of the cloud and settings of their own.
/// The user's rclone settings are never touched.
/// COVE_RCLONE names another rclone to test with.
private let tested = ProcessInfo.processInfo.environment["COVE_RCLONE"].map { URL(filePath: $0) } ?? Rclone.find()

@Suite(.enabled(if: tested != nil)) struct RcloneTests {
    @Test func setsUpAnEncryptedDriveAndConnectsIt() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "CoveRclone-\(UUID().uuidString)", directoryHint: .isDirectory)
        let cloud = root.appending(path: "cloud", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        defer { chmod(root.appending(path: "Drives/Geheim").path, 0o700); try? FileManager.default.removeItem(at: root) }
        let config = root.appending(path: "rclone.conf")
        try Data().write(to: config)
        let rclone = Rclone(tool: try #require(tested), config: config, drives: root.appending(path: "Drives", directoryHint: .isDirectory), cache: root.appending(path: "cache"))
        #expect(try rclone.remotes().isEmpty)

        let setup = try await RcloneSetup(rclone)
        try await setup.add("Wolke", type: "alias", ["remote": cloud.path])
        await #expect(throws: Rclone.Problem.self) { try await setup.add("Wolke", type: "alias", ["remote": "/"]) }
        try await setup.addEncrypted("Geheim", in: "Wolke", folder: "Verschlüsselt", password: "richtig", salt: "")
        #expect(try rclone.remotes() == [.init(name: "Geheim", type: "crypt"), .init(name: "Wolke", type: "alias")])
        let saved = try String(contentsOf: config, encoding: .utf8)
        #expect(!saved.contains("richtig"))

        // Files written to the drive arrive in the cloud, unreadable there.
        let drive = try rclone.connect("Geheim")
        #expect(rclone.isConnected("Geheim"))
        do {
            try Data("Hallo Welt".utf8).write(to: drive.appending(path: "Notiz.txt"))
            #expect(try DirectoryReader.read(drive).map(\.name) == ["Notiz.txt"])
            let hidden = cloud.appending(path: "Verschlüsselt")
            for _ in 0..<150 where (try? FileManager.default.contentsOfDirectory(atPath: hidden.path))?.isEmpty != false { usleep(100_000) }
            let stored = try FileManager.default.contentsOfDirectory(atPath: hidden.path)
            #expect(stored.count == 1 && stored.first != "Notiz.txt")
            if let name = stored.first { #expect(try !Data(contentsOf: hidden.appending(path: name)).contains("Hallo".utf8)) }
            // Everyday work: folders, copies, new names. There is no Trash, so moving something there fails.
            let source = root.appending(path: "Bild.dat")
            try Data(repeating: 7, count: 3_000_000).write(to: source)
            // A tag, which the drive can't keep.
            #expect(setxattr(source.path, "user.test", "x", 1, 0, 0) == 0)
            let work = FileOperations(), folder = drive.appending(path: "Ordner", directoryHint: .isDirectory)
            try FileOperations.makeFolder(folder)
            let copied = work.transfer([source], to: folder, move: false, copyWord: "Kopie")
            #expect(copied.failures.isEmpty && copied.results.first.map { FileManager.default.contentsEqual(atPath: $0.path, andPath: source.path) } == true)
            let trashed = work.moveToTrash([drive.appending(path: "Notiz.txt")])
            #expect(trashed.failures.count == 1 && FileOperations.exists(drive.appending(path: "Notiz.txt")))
            #expect(work.rename(drive.appending(path: "Notiz.txt"), to: "Neu.txt").failures.isEmpty)
            let back = work.transfer([folder], to: root, move: false, copyWord: "Kopie")
            #expect(back.failures.isEmpty && FileManager.default.contentsEqual(atPath: root.appending(path: "Ordner/Bild.dat").path, andPath: source.path))

            // Deleting for good: only inside a connected drive, never the drive itself or anything on this Mac.
            for safe in [source, drive, rclone.drives, folder.appending(path: ".."), root.appending(path: "Ordner")] {
                #expect(work.deleteForGood([safe], drives: rclone.drives).failures.first?.error as? FileOperations.Problem == .notOnCloudDrive)
            }
            // The same drive, but not one of these drives.
            #expect(work.deleteForGood([folder], drives: root).failures.count == 1)
            #expect(FileOperations.exists(source) && FileOperations.exists(folder.appending(path: "Bild.dat")) && FileOperations.exists(root.appending(path: "Ordner/Bild.dat")))
            let gone = work.deleteForGood([folder, drive.appending(path: "fehlt.txt")], drives: rclone.drives)
            #expect(gone.failures.map(\.url.lastPathComponent) == ["fehlt.txt"] && gone.steps.isEmpty)
            #expect(try DirectoryReader.read(drive).map(\.name) == ["Neu.txt"])
        } catch { Issue.record(error) }
        try rclone.disconnect("Geheim")
        #expect(FileOperations().deleteForGood([drive.appending(path: "Neu.txt")], drives: rclone.drives).failures.count == 1)
        #expect(!rclone.isConnected("Geheim"))
        // Without the drive, its place takes no files that would be hidden later.
        #expect(throws: (any Error).self) { try Data().write(to: drive.appending(path: "verirrt.txt")) }

        // The same folder with another password: refused, and nothing is left behind.
        await #expect(throws: RcloneSetup.EncryptionProblem.self) {
            try await setup.addEncrypted("Falsch", in: "Wolke", folder: "Verschlüsselt", password: "falsch", salt: "")
        }
        #expect(try await setup.names().sorted() == ["Geheim", "Wolke"])
        try await setup.addEncrypted("Nochmal", in: "Wolke", folder: "Verschlüsselt", password: "richtig", salt: "")
        setup.stop()

        #expect(throws: Rclone.Problem.self) { try rclone.connect("Gibt es nicht", timeout: 10) }
    }

    @Test func names() {
        for name in ["Google Drive", "Büro-1", "a@b.de"] { #expect(Rclone.isValid(name: name)) }
        for name in ["", " a", "a ", "../x", "a/b", "a:b", "-x", "x\ny"] { #expect(!Rclone.isValid(name: name)) }
    }

    @Test func onlyHarmlessCommands() {
        for command in ["delete", "purge", "sync", "move"] {
            #expect(throws: CocoaError.self) { try FileOperations.rclone(URL(filePath: "/usr/bin/true"), [command]) }
        }
    }
}

@Suite struct FastReadingTests {
    /// The fast way of reading has to give the same answers as the thorough one.
    @Test func bothWaysAgree() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "CoveFast-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        try files.createDirectory(at: root.appending(path: "Ordner"), withIntermediateDirectories: true)
        try files.createDirectory(at: root.appending(path: "Paket.app/Contents"), withIntermediateDirectories: true)
        for name in ["Über uns.txt", "a:b.txt", "ohne Endung", "bild.PNG", ".versteckt", "unsichtbar.txt", "ohne Anzeige.pdf", "leer.xyz", "👩‍👩‍👧.md"] {
            try Data(name.utf8).write(to: root.appending(path: name))
        }
        try files.createSymbolicLink(at: root.appending(path: "Link.txt"), withDestinationURL: root.appending(path: "bild.PNG"))
        var hidden = root.appending(path: "unsichtbar.txt"), values = URLResourceValues()
        values.isHidden = true
        try hidden.setResourceValues(values)
        var ending = root.appending(path: "ohne Anzeige.pdf")
        values = URLResourceValues()
        values.hasHiddenExtension = true
        try ending.setResourceValues(values)
        for includeHidden in [true, false] {
            var kinds: [String: String] = [:]
            let fast = try #require(BulkReader.read(root, includeHidden: includeHidden, &kinds)).sorted { $0.url.path < $1.url.path }
            let slow = try DirectoryReader.readOneByOne(root, includeHidden: includeHidden).sorted { $0.url.path < $1.url.path }
            for (a, b) in zip(fast, slow) { #expect(a == b) }
            #expect(fast.count == (includeHidden ? 12 : 10))
        }
    }

    @Test func roughOrderDoesNotChangeTheResult() {
        let words = ["Datei", "datei", "Über", "uber", "_x", "Z-1", "Bild 007", "bild 7", "ß", "10", "9", "日本", "a.b", "a b"]
        let items = (0..<1500).map { i in
            FileItem(url: URL(filePath: "/x/\(i)"), name: "\(words[i % words.count]) \(i * 7919 % 1500)", isFolder: i % 9 == 0, size: 1, modified: nil, kind: "")
        }
        let exact = items.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        #expect(ListOrder().sorted(items).map(\.name) == exact.map(\.name))
    }
}

struct RcloneDownloadTests {
    @Test func refusesAnotherFile() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "CoveTools-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fake = root.appending(path: "rclone.zip")
        try Data("not rclone".utf8).write(to: fake)
        #expect(throws: RcloneDownload.Problem.self) { try RcloneDownload.unpack(fake, in: root.appending(path: "Tools")) }
        #expect(RcloneDownload.installed(in: root.appending(path: "Tools")) == nil)
    }

    /// Loads the real thing, 33 MB, so only when asked for: COVE_TOOLS names the folder it goes to.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["COVE_TOOLS"] != nil)) func downloadsTheRealOne() async throws {
        let tools = URL(filePath: try #require(ProcessInfo.processInfo.environment["COVE_TOOLS"]), directoryHint: .isDirectory)
        let steps = Steps()
        let tool = try await RcloneDownload.install(in: tools) { steps.add($0) }
        #expect(RcloneDownload.installed(in: tools)?.path == tool.path)
        #expect(steps.all.count > 2 && steps.all.allSatisfy { (0...1).contains($0) })
        #expect(try Rclone(tool: tool, config: tools.appending(path: "none.conf")).remotes().isEmpty)
        // A second time changes nothing.
        #expect(try await RcloneDownload.install(in: tools).path == tool.path)
    }

    private final class Steps: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Double] = []
        var all: [Double] { lock.withLock { values } }
        func add(_ value: Double) { lock.withLock { values.append(value) } }
    }
}
