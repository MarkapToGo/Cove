import Foundation
import UniformTypeIdentifiers

/// Lists a folder with a single system call for hundreds of files, instead of several calls for each file.
/// Plain files are described from that alone. Folders, links and anything unusual are left to `DirectoryReader`.
enum BulkReader {
    /// What one kind of file ending means. The same for every file that has it.
    struct Ending { let kind: String }

    /// Nil if this disk can't do it. The caller then reads file by file.
    static func read(_ folder: URL, includeHidden: Bool, _ kinds: inout [String: String]) -> [FileItem]? {
        let descriptor = open(folder.path(percentEncoded: false), O_RDONLY | O_DIRECTORY)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }

        var wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE)
            | attrgroup_t(ATTR_CMN_MODTIME) | attrgroup_t(ATTR_CMN_FNDRINFO) | attrgroup_t(ATTR_CMN_FLAGS)
        wanted.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)

        let size = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { buffer.deallocate() }
        var items: [FileItem] = [], endings: [String: Ending] = [:]
        // Inside a linked folder, files are named by their real place.
        let given = folder.standardizedFileURL.path(percentEncoded: false), real = DirectoryReader.canonicalPath(folder)
        let isLinked = real.caseInsensitiveCompare(given.count > 1 && given.hasSuffix("/") ? String(given.dropLast()) : given) != .orderedSame
        let base = URL(filePath: isLinked ? real : folder.path(percentEncoded: false), directoryHint: .isDirectory)

        while true {
            let count = getattrlistbulk(descriptor, &wanted, buffer, size, 0)
            if count < 0 { return nil }
            if count == 0 { return items }
            var entry = buffer
            for _ in 0..<count {
                defer { entry += Int(entry.loadUnaligned(as: UInt32.self)) }
                guard let found = Entry(entry) else { return nil }
                let isHidden = found.name.hasPrefix(".") || found.flags & UInt32(UF_HIDDEN) != 0 || found.finderFlags & 0x4000 != 0
                if isHidden, !includeHidden { continue }
                let ending = (found.name as NSString).pathExtension.lowercased()
                // A stored type, a hidden ending or no ending at all needs a closer look.
                let isPlain = found.type == UInt32(VREG.rawValue) && !found.hasStoredType && found.finderFlags & 0x10 == 0 && !ending.isEmpty
                guard isPlain, let size = found.size else {
                    let url = base.appending(path: found.name, directoryHint: found.type == UInt32(VDIR.rawValue) ? .isDirectory : .notDirectory)
                    if let item = DirectoryReader.item(url, &kinds) { items.append(item) }
                    continue
                }
                let url = base.appending(path: found.name, directoryHint: .notDirectory)
                let known = endings[ending] ?? Ending(kind: DirectoryReader.describe(url))
                endings[ending] = known
                items.append(FileItem(
                    url: url, name: found.name.contains(":") ? found.name.replacing(":", with: "/") : found.name, isFolder: false,
                    isHidden: isHidden, size: size, modified: found.modified, kind: known.kind
                ))
            }
        }
    }

    /// One file, as the system packs it: the attributes that were returned, in a fixed order.
    private struct Entry {
        var name = "", type: UInt32 = 0, modified: Date?, finderFlags: UInt16 = 0, hasStoredType = false, flags: UInt32 = 0, size: Int64?

        init?(_ start: UnsafeMutableRawPointer) {
            var place = start + 4
            func next<T>(_ type: T.Type) -> T {
                defer { place += MemoryLayout<T>.size }
                return place.loadUnaligned(as: type)
            }
            let returned = next(attribute_set_t.self)
            func has(_ attribute: Int32) -> Bool { returned.commonattr & attrgroup_t(bitPattern: attribute) != 0 }
            guard has(ATTR_CMN_NAME), has(ATTR_CMN_OBJTYPE) else { return nil }
            let reference = place
            let offset = next(attrreference_t.self)
            guard let text = String(validatingCString: (reference + Int(offset.attr_dataoffset)).assumingMemoryBound(to: CChar.self)) else { return nil }
            name = text
            type = next(UInt32.self)
            if has(ATTR_CMN_MODTIME) {
                let time = next(timespec.self)
                modified = Date(timeIntervalSinceReferenceDate: Double(time.tv_sec) - Date.timeIntervalBetween1970AndReferenceDate + Double(time.tv_nsec) / 1e9)
            }
            if has(ATTR_CMN_FNDRINFO) {
                // 32 bytes: the file's old-style type and creator, then its flags.
                hasStoredType = place.loadUnaligned(as: UInt64.self) != 0
                finderFlags = UInt16(bigEndian: place.loadUnaligned(fromByteOffset: 8, as: UInt16.self))
                place += 32
            }
            if has(ATTR_CMN_FLAGS) { flags = next(UInt32.self) }
            if returned.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0 { size = next(Int64.self) }
        }
    }
}
