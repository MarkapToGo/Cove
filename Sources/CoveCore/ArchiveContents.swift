import Foundation

/// What is inside an archive, without unpacking it.
public final class ArchiveItem: Sendable {
    public let path: String, size: Int64?, date: Date?, isFolder: Bool
    public let children: [ArchiveItem]
    public var name: String { path.split(separator: "/").last.map(String.init) ?? path }

    init(path: String, size: Int64?, date: Date?, isFolder: Bool, children: [ArchiveItem]) {
        self.path = path; self.size = size; self.date = date; self.isFolder = isFolder; self.children = children
    }

    /// How large they are together. An archive can claim any sizes, also some whose sum is larger than any number.
    public static func total(_ items: [ArchiveItem]) -> Int64 {
        items.reduce(0) { sum, item in
            let (new, isTooLarge) = sum.addingReportingOverflow(item.size ?? 0)
            return isTooLarge ? .max : new
        }
    }

    private struct Line { var size: Int64? = nil, date: Date? = nil, isFolder: Bool }

    /// Reads the list bsdtar makes in its "mtree" format: one item per line, with unusual letters as numbers.
    /// Folders in folders without end would need more room than a thread has, so that is an error. No real archive goes this deep.
    static func tree(fromList list: String) throws -> [ArchiveItem] {
        var lines: [String: Line] = [:], inside: [String: [String]] = [:]
        for line in list.split(separator: "\n") where !line.hasPrefix("#") && !line.hasPrefix("/set") {
            var words = line.split(separator: " ")
            guard !words.isEmpty else { continue }
            let parts = plain(words.removeFirst()).split(separator: "/").filter { $0 != "." }
            // Finder's own notes are not for reading.
            guard let last = parts.last, parts.first != "__MACOSX", !last.hasPrefix("._") else { continue }
            guard parts.count <= 200 else { throw FileOperations.Problem.archiveUnreadable }
            var item = Line(isFolder: false)
            for word in words {
                if word == "type=dir" { item.isFolder = true }
                if word.hasPrefix("size=") { item.size = Int64(word.dropFirst(5)) }
                if word.hasPrefix("time=") { item.date = Double(word.dropFirst(5)).map(Date.init(timeIntervalSince1970:)) }
            }
            // Some archives don't mention the folders around their files.
            var path = ""
            for part in parts.dropLast() {
                let parent = path
                path += (path.isEmpty ? "" : "/") + part
                if lines[path] == nil { lines[path] = Line(isFolder: true); inside[parent, default: []].append(path) }
            }
            let full = path + (path.isEmpty ? "" : "/") + last
            if lines[full] == nil { inside[path, default: []].append(full) } else if lines[full]?.isFolder == true { item.isFolder = true }
            lines[full] = item
        }
        func build(_ parent: String) -> [ArchiveItem] {
            (inside[parent] ?? []).map { path in
                let line = lines[path]!, children = build(path)
                // A folder is as large as what is in it.
                let size = line.isFolder ? Self.total(children) : line.size
                return ArchiveItem(path: path, size: size, date: line.date, isFolder: line.isFolder, children: children)
            }
            .sorted { $0.isFolder != $1.isFolder ? $0.isFolder : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        return build("")
    }

    /// "\040" is a space, and so on.
    private static func plain(_ word: Substring) -> String {
        let bytes = Array(word.utf8)
        var result: [UInt8] = [], index = 0
        while index < bytes.count {
            if bytes[index] == 0x5c, index + 3 < bytes.count, let code = UInt8(String(decoding: bytes[(index + 1)...(index + 3)], as: UTF8.self), radix: 8) {
                result.append(code)
                index += 4
            } else { result.append(bytes[index]); index += 1 }
        }
        return String(decoding: result, as: UTF8.self)
    }
}
