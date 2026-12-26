import Foundation

/// A tag as Finder stores it: a name and one of seven colors.
public struct Tag: Sendable, Hashable {
    /// The numbers are Finder's own.
    public enum Color: Int, Sendable, CaseIterable { case none, gray, green, purple, blue, yellow, red, orange }

    public let name: String
    public let color: Color
    public init(_ name: String, _ color: Color) { self.name = name; self.color = color }

    /// The seven colors in the order Finder shows them.
    public static let colors: [Color] = [.red, .orange, .yellow, .green, .blue, .purple, .gray]

    static let attribute = "com.apple.metadata:_kMDItemUserTags"

    /// Fast enough to ask for every row that comes on screen.
    public static func of(_ url: URL) -> [Tag] {
        let path = url.path(percentEncoded: false)
        let size = getxattr(path, attribute, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return [] }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(path, attribute, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        guard read == size, let entries = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] else { return [] }
        return entries.map { entry in
            let parts = entry.split(separator: "\n", omittingEmptySubsequences: false)
            return Tag(String(parts.first ?? ""), parts.count > 1 ? Int(parts[1]).flatMap(Color.init) ?? .none : .none)
        }
    }
}

/// What the info window shows and can change about an item.
public struct FileFacts: Sendable, Equatable {
    public var created, modified, opened: Date?
    public var mode: UInt16
    public var isLocked: Bool
    public var owner, group: String
    /// Only the owner may change permissions.
    public var isMine: Bool

    public init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path(percentEncoded: false), &info) == 0 else { return nil }
        func date(_ time: timespec) -> Date { Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9) }
        created = date(info.st_birthtimespec)
        modified = date(info.st_mtimespec)
        opened = (try? url.resourceValues(forKeys: [.contentAccessDateKey]))?.contentAccessDate ?? date(info.st_atimespec)
        mode = info.st_mode & 0o7777
        isLocked = info.st_flags & UInt32(UF_IMMUTABLE) != 0
        owner = getpwuid(info.st_uid).map { String(cString: $0.pointee.pw_name) } ?? String(info.st_uid)
        group = getgrgid(info.st_gid).map { String(cString: $0.pointee.gr_name) } ?? String(info.st_gid)
        isMine = info.st_uid == getuid()
    }

    public enum Who: Int, Sendable, CaseIterable { case owner = 6, group = 3, everyone = 0 }
    public enum Access: Int, Sendable, CaseIterable { case none = 0, read = 4, write = 2, readWrite = 6 }

    public func access(_ who: Who) -> Access { Access(rawValue: Int(mode >> UInt16(who.rawValue)) & 6) ?? .none }

    /// Folders and programs keep working: whoever may read them may also open them.
    public static func mode(_ mode: UInt16, giving access: Access, to who: Who, isFolder: Bool) -> UInt16 {
        let shift = UInt16(who.rawValue), old = mode >> shift & 7
        var new = UInt16(access.rawValue)
        if isFolder ? access != .none : old & 1 != 0 && new & 4 != 0 { new |= 1 }
        return mode & ~(7 << shift) | new << shift
    }
}
