import Foundation
import Synchronization
import Testing
@testable import CoveCore

/// A throwaway folder that removes itself.
final class Sandbox {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "cove-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func file(_ name: String, bytes: Int = 0) throws -> URL {
        let file = url.appending(path: name)
        try Data(count: bytes).write(to: file)
        return file
    }
    @discardableResult
    func folder(_ name: String) throws -> URL {
        let folder = url.appending(path: name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

struct ReaderTests {
    @Test func readsFilesFoldersAndSizes() throws {
        let box = try Sandbox()
        try box.file("notes.txt", bytes: 1234)
        try box.folder("Photos")
        try box.folder("Tool.app")
        let items = Dictionary(uniqueKeysWithValues: try DirectoryReader.read(box.url).map { ($0.url.lastPathComponent, $0) })
        #expect(items.count == 3)
        #expect(items["notes.txt"]?.size == 1234)
        #expect(items["notes.txt"]?.isFolder == false)
        #expect(items["notes.txt"]?.kind.isEmpty == false)
        #expect(items["Photos"]?.isFolder == true)
        #expect(items["Photos"]?.size == nil)
        #expect(items["Tool.app"]?.isFolder == false, "apps open, they are not stepped into")
    }

    @Test func namesMatchWhatTheSystemShows() throws {
        let box = try Sandbox()
        for name in ["Rechnung 1:2.txt", "Übersicht.pdf", "ohne Endung", "archive.tar.gz"] { try box.file(name) }
        try box.folder("Ordner.mit.Punkt")
        try box.folder("Tool.app")
        for item in try DirectoryReader.read(box.url) {
            let system = try item.url.resourceValues(forKeys: [.localizedNameKey]).localizedName
            #expect(item.name == system)
        }
    }

    @Test func applicationsIncludeApplesOwn() throws {
        let names = try DirectoryReader.read(URL(filePath: "/Applications")).map(\.url.lastPathComponent)
        #expect(names.contains("TextEdit.app"))
        #expect(names.filter { $0 == "Utilities" }.count == 1, "nothing is listed twice")
        #expect(Set(names).count == names.count)
    }

    /// The search has to find what the list shows, by the name it shows.
    @Test func searchFindsWhatTheListShows() throws {
        func find(_ folder: URL, _ words: String, isDeep: Bool) -> [String] {
            let found = Mutex<[String]>([])
            FolderSearch.find(in: folder, isDeep: isDeep, includeHidden: false, cancellation: .init(), matches: NameMatch.filter(words, tags: [])) { more in found.withLock { $0 += more.map(\.item.url.path) } }
            return found.withLock { $0 }
        }
        let apps = URL(filePath: "/Applications", directoryHint: .isDirectory)
        #expect(find(apps, "textedit", isDeep: false) == ["/System/Applications/TextEdit.app"])
        #expect(find(apps, "terminal", isDeep: true).contains("/System/Applications/Utilities/Terminal.app"))
        #expect(!find(apps, "utilities", isDeep: true).contains("/System/Applications/Utilities"), "nothing is found twice")
        // Folders can have another name in each language, as "Pictures" is called "Bilder".
        let box = try Sandbox(), folder = try box.folder("Pictures.localized"), words = try box.folder("Pictures.localized/.localized")
        try Data("\"Pictures\" = \"Bilder\";".utf8).write(to: words.appending(path: "en.strings"))
        #expect(DirectoryReader.item(at: folder)?.name == "Bilder")
        for isDeep in [false, true] { for name in ["bilder", "pictures"] { #expect(find(box.url, name, isDeep: isDeep).map { ($0 as NSString).lastPathComponent } == ["Pictures.localized"]) } }
    }

    @Test func hiddenFilesOnlyWhenAsked() throws {
        let box = try Sandbox()
        try box.file(".secret")
        try box.file("plain")
        #expect(try DirectoryReader.read(box.url).count == 1)
        #expect(try DirectoryReader.read(box.url, includeHidden: true).count == 2)
        // Through a link it is the same, also in the thorough way, and also what is said about a closed folder.
        let real = try box.folder("Echt"), link = box.url.appending(path: "Link")
        try Data().write(to: real.appending(path: "a.txt"))
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        #expect(try DirectoryReader.read(link).map(\.url.path) == DirectoryReader.readOneByOne(link, includeHidden: false).map(\.url.path))
        chmod(real.path, 0)
        defer { chmod(real.path, 0o700) }
        #expect(throws: CocoaError(.fileReadNoPermission)) { do { _ = try DirectoryReader.read(link) } catch { throw CocoaError((error as! CocoaError).code) } }
    }

    @Test func emptyMissingAndForbiddenFolders() throws {
        let box = try Sandbox()
        #expect(try DirectoryReader.read(box.url).isEmpty)
        #expect(throws: (any Error).self) { try DirectoryReader.read(box.url.appending(path: "missing")) }
        let locked = try box.folder("locked")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(throws: (any Error).self) { try DirectoryReader.read(locked) }
    }

    @Test func linksLeadToTheirFolder() throws {
        let box = try Sandbox()
        let real = try box.folder("real")
        let file = try box.file("file.txt")
        let link = box.url.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let target = try #require(DirectoryReader.folderTarget(of: link))
        #expect(DirectoryReader.canonicalPath(target) == DirectoryReader.canonicalPath(real))
        #expect(DirectoryReader.folderTarget(of: file) == nil)
        let broken = box.url.appending(path: "broken")
        try FileManager.default.createSymbolicLink(at: broken, withDestinationURL: box.url.appending(path: "gone"))
        #expect(DirectoryReader.folderTarget(of: broken) == nil)
        #expect(try DirectoryReader.read(box.url).count == 4)
    }

    @Test func readsAndSortsALargeFolderQuickly() throws {
        let box = try Sandbox()
        for i in 0..<20_000 { #expect(FileManager.default.createFile(atPath: box.url.path + "/file \(i).txt", contents: nil)) }
        var items: [FileItem] = []
        let time = try ContinuousClock().measure { items = ListOrder().sorted(try DirectoryReader.read(box.url)) }
        print("20,000 files read and sorted in \(time)")
        #expect(items.count == 20_000)
        #expect(items[10].name.contains("10"), "numbers sort like Finder: 9 before 10")
        #expect(time < .seconds(3))
    }
}

struct SortTests {
    let items = [
        FileItem(url: URL(filePath: "/b10"), name: "b10", isFolder: false, size: 5, modified: Date(timeIntervalSince1970: 3), kind: "Text"),
        FileItem(url: URL(filePath: "/b2"), name: "b2", isFolder: false, size: 9, modified: Date(timeIntervalSince1970: 1), kind: "Bild"),
        FileItem(url: URL(filePath: "/z"), name: "z", isFolder: true, size: nil, modified: Date(timeIntervalSince1970: 2), kind: "Ordner"),
        FileItem(url: URL(filePath: "/Ä"), name: "Ä", isFolder: false, size: 5, modified: nil, kind: "Text"),
    ]
    func names(_ order: ListOrder) -> [String] { order.sorted(items).map(\.name) }

    @Test func byName() {
        #expect(names(ListOrder(.name)) == ["z", "Ä", "b2", "b10"])
        #expect(names(ListOrder(.name, ascending: false)) == ["z", "b10", "b2", "Ä"])
    }
    @Test func byOtherColumns() {
        #expect(names(ListOrder(.size, ascending: false)) == ["b2", "Ä", "b10", "z"])
        #expect(names(ListOrder(.modified)) == ["Ä", "b2", "z", "b10"])
        #expect(names(ListOrder(.kind)) == ["b2", "z", "Ä", "b10"])
    }
}

struct HistoryTests {
    @Test func backAndForward() {
        let (a, b, c) = (URL(filePath: "/a"), URL(filePath: "/b"), URL(filePath: "/c"))
        var history = NavigationHistory(a)
        #expect(!history.canGoBack && !history.canGoForward)
        let visits = [history.visit(b), history.visit(b), history.visit(c)]
        #expect(visits == [true, false, true])
        history.goBack(); history.goBack()
        #expect(history.current == a && !history.canGoBack && history.canGoForward)
        history.goForward()
        #expect(history.current == b)
        history.visit(a)
        #expect(!history.canGoForward, "a new visit clears forward")
    }
}

struct WatcherTests {
    @Test func reportsChangesInFolderAndSubfolder() async throws {
        let box = try Sandbox()
        let sub = try box.folder("sub")
        let (changes, feed) = AsyncStream.makeStream(of: FolderWatcher.Change.self)
        let watcher = try #require(FolderWatcher(box.url, latency: 0.05) { feed.yield($0) })
        Task { try await Task.sleep(for: .seconds(8)); feed.finish() }
        try await Task.sleep(for: .milliseconds(300))
        try box.file("new.txt")
        try Data().write(to: sub.appending(path: "inner.txt"))
        let wanted: Set = [DirectoryReader.canonicalPath(box.url), DirectoryReader.canonicalPath(sub)]
        var seen: Set<String> = []
        for await change in changes {
            seen.formUnion(change.folders)
            if wanted.isSubset(of: seen) { break }
        }
        #expect(wanted.isSubset(of: seen))
        withExtendedLifetime(watcher) {}
    }
}

struct SafetyTests {
    /// Only FileOperations may change files, and it deletes in exactly two places: its own unfinished or temporary copies, and items on cloud drives.
    @Test func onlyOneFileChangesFiles() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let changing = ["removeItem", "trashItem", "moveItem", "copyItem", "replaceItem", "createFile", "createDirectory",
                        "createSymbolicLink", "linkItem", "setAttributes", "setResourceValue", ".write(to", "FileHandle(for",
                        "unlink(", "rename(path", "renamex_np", "copyfile(", "rmdir(", "mkdir(", "recycle(", "Process()", "unmountAndEject"]
        let files = try #require(FileManager.default.enumerator(at: root.appending(path: "Sources"), includingPropertiesForKeys: nil))
        var checked = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            checked += 1
            if file.lastPathComponent == "FileOperations.swift" {
                #expect(text.components(separatedBy: "removeItem").count == 3)
                #expect(!text.contains("unlink(") && !text.contains("rmdir("))
                continue
            }
            for word in changing { #expect(!text.contains(word), "\(file.lastPathComponent) uses \(word)") }
        }
        #expect(checked > 5)
    }
}
