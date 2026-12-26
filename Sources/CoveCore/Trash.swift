import Foundation

/// Something in the Trash, and where it came from.
public struct TrashedItem: Sendable, Identifiable, Equatable {
    public let url: URL
    /// Nil if nobody noted it.
    public let original: URL?
    public let deleted: Date?
    public let file: FileItem?
    public var id: URL { url }
    /// The Trash changes a name that is taken there, so the old name is the better one.
    public var name: String { (original?.lastPathComponent ?? url.lastPathComponent).replacingOccurrences(of: ":", with: "/") }

    public init(url: URL, original: URL?, deleted: Date?, file: FileItem?) {
        (self.url, self.original, self.deleted, self.file) = (url, original, deleted, file)
    }
}

/// What Cove itself noted about something it moved to the Trash.
public struct TrashNote: Sendable, Equatable {
    public let original: URL, deleted: Date
    /// The file's number on its disk. If something else has the same name in the Trash by now, the note doesn't count.
    public let file: UInt64
    public init(original: URL, deleted: Date, file: UInt64) { (self.original, self.deleted, self.file) = (original, deleted, file) }

    /// Nil if nothing is there. Works in a closed Trash too, as long as the name is known.
    public static func number(of url: URL) -> UInt64? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info.st_ino : nil
    }
}

/// One folder that macOS uses as the Trash of a disk.
public struct TrashFolder: Sendable, Equatable {
    public let folder: URL
    /// Old places are noted from here on.
    public let disk: URL
    public init(folder: URL, disk: URL) { self.folder = folder; self.disk = disk }

    /// The one in the home folder, the one of iCloud Drive, and one on every other disk.
    public static func all(disks: [URL]) -> [TrashFolder] {
        let start = URL(filePath: "/", directoryHint: .isDirectory), home = URL.homeDirectory
        return [
            TrashFolder(folder: home.appending(path: ".Trash", directoryHint: .isDirectory), disk: start),
            TrashFolder(folder: home.appending(path: "Library/Mobile Documents/.Trash", directoryHint: .isDirectory), disk: start),
            TrashFolder(folder: home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs/.Trash", directoryHint: .isDirectory), disk: start),
        ] + disks.filter { $0.path != "/" }.map { TrashFolder(folder: $0.appending(path: ".Trashes/\(getuid())", directoryHint: .isDirectory), disk: $0) }
    }

    /// Everything inside, newest first, and whether macOS kept a folder closed. Then only what Cove noted is known.
    public static func read(_ folders: [TrashFolder], notes: [String: TrashNote]) -> (items: [TrashedItem], isBlocked: Bool) {
        var items: [TrashedItem] = [], isBlocked = false
        for trash in folders {
            guard let entries = try? FileManager.default.contentsOfDirectory(at: trash.folder, includingPropertiesForKeys: [.addedToDirectoryDateKey]) else {
                let code = errno(opening: trash.folder)
                guard code == EPERM || code == EACCES else { continue }
                isBlocked = true
                let prefix = trash.folder.path + "/"
                for (path, note) in notes where path.hasPrefix(prefix) {
                    let url = URL(filePath: path)
                    guard TrashNote.number(of: url) == note.file else { continue }
                    items.append(TrashedItem(url: url, original: note.original, deleted: note.deleted, file: DirectoryReader.item(at: url)))
                }
                continue
            }
            let places = (try? Data(contentsOf: trash.folder.appending(path: ".DS_Store"))).map(PutBackRecords.read) ?? [:]
            for url in entries where ![".DS_Store", ".localized"].contains(url.lastPathComponent) {
                let note = notes[trash.folder.appending(path: url.lastPathComponent).path].flatMap { $0.file == TrashNote.number(of: url) ? $0 : nil }, place = places[url.lastPathComponent.precomposedStringWithCanonicalMapping]
                let original = note?.original ?? place.map { trash.disk.appending(path: $0.folder, directoryHint: .isDirectory).appending(path: $0.name ?? url.lastPathComponent) }
                let added = (try? url.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate
                items.append(TrashedItem(url: url, original: original, deleted: added ?? note?.deleted, file: DirectoryReader.item(at: url)))
            }
        }
        return (items.sorted { ($0.deleted ?? .distantPast) > ($1.deleted ?? .distantPast) }, isBlocked)
    }

    private static func errno(opening folder: URL) -> Int32 {
        guard let handle = opendir(folder.path) else { return Darwin.errno }
        closedir(handle)
        return 0
    }
}

/// Reads the old places from the hidden file in which macOS notes them (".DS_Store"). It is a small tree of records.
/// Nothing in it is trusted: every step checks its bounds.
enum PutBackRecords {
    struct Place: Equatable { var folder = "", name: String? }

    static func read(_ data: Data) -> [String: Place] {
        var reader = Reader(bytes: [UInt8](data))
        return reader.places() ?? [:]
    }

    private struct Reader {
        let bytes: [UInt8]
        var found: [String: Place] = [:]
        var visited = Set<Int>()

        init(bytes: [UInt8]) { self.bytes = bytes }

        func number(_ at: Int) -> Int? {
            guard at >= 0, at + 4 <= bytes.count else { return nil }
            return Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
        }

        func code(_ at: Int) -> String? {
            guard at >= 0, at + 4 <= bytes.count else { return nil }
            return String(decoding: bytes[at..<at + 4], as: UTF8.self)
        }

        func text(_ at: Int, _ count: Int) -> String? {
            guard at >= 0, count >= 0, count <= 4096, at + count * 2 <= bytes.count else { return nil }
            return String(decoding: (0..<count).map { UInt16(bytes[at + $0 * 2]) << 8 | UInt16(bytes[at + $0 * 2 + 1]) }, as: UTF16.self)
        }

        mutating func places() -> [String: Place]? {
            guard code(4) == "Bud1", let info = number(8).map({ $0 + 4 }), let count = number(info), count > 0, count < 100_000 else { return nil }
            let blocks = (0..<count).map { number(info + 8 + $0 * 4) ?? 0 }
            // The list of blocks is padded to a multiple of 256. After it comes the table of contents.
            var at = info + 8 + (count + 255) / 256 * 256 * 4
            guard let entries = number(at), entries < 1000 else { return nil }
            at += 4
            var tree: Int?
            for _ in 0..<entries {
                guard at < bytes.count else { return nil }
                let length = Int(bytes[at])
                guard at + 1 + length <= bytes.count else { return nil }
                if String(decoding: bytes[at + 1..<at + 1 + length], as: UTF8.self) == "DSDB" { tree = number(at + 1 + length) }
                at += 5 + length
            }
            func start(_ block: Int) -> Int? { blocks.indices.contains(block) ? blocks[block] & ~0x1F + 4 : nil }
            guard let tree, let head = start(tree), let root = number(head) else { return nil }
            var waiting = [root]
            while let block = waiting.popLast() {
                guard visited.insert(block).inserted, var at = start(block), let last = number(at), let count = number(at + 4), count < 100_000 else { continue }
                at += 8
                if last != 0 { waiting.append(last) }
                for _ in 0..<count {
                    if last != 0 {
                        guard let child = number(at) else { break }
                        waiting.append(child)
                        at += 4
                    }
                    guard let next = record(at) else { break }
                    at = next
                }
            }
            return found.filter { !$0.value.folder.isEmpty }
        }

        /// Reads one record and gives the place of the next.
        private mutating func record(_ start: Int) -> Int? {
            guard let length = number(start), let name = text(start + 4, length) else { return nil }
            var at = start + 4 + length * 2
            guard let what = code(at), let type = code(at + 4) else { return nil }
            at += 8
            switch type {
            case "bool": return at + 1
            case "long", "shor", "type": return at + 4
            case "comp", "dutc": return at + 8
            case "blob": return number(at).map { at + 4 + $0 }
            case "ustr":
                guard let count = number(at), let value = text(at + 4, count) else { return nil }
                let key = name.precomposedStringWithCanonicalMapping
                if what == "ptbL" { found[key, default: Place()].folder = value.isEmpty ? "/" : value }
                if what == "ptbN" { found[key, default: Place()].name = value }
                return at + 4 + count * 2
            default: return nil
            }
        }
    }
}
