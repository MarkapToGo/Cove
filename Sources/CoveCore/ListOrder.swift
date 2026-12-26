import Foundation

public struct ListOrder: Sendable, Equatable {
    public enum Key: String, Sendable, CaseIterable {
        case name, modified, size, kind
    }

    public var key: Key
    public var ascending: Bool
    /// Only matters when sorting by name.
    public var foldersOnTop: Bool

    public init(_ key: Key = .name, ascending: Bool = true, foldersOnTop: Bool = true) {
        self.key = key
        self.ascending = ascending
        self.foldersOnTop = foldersOnTop
    }

    /// Ties always fall back to the name, A to Z.
    /// Folders have no size of their own. Measured ones can be handed in, by path.
    public func sorted(_ items: [FileItem], measured: [String: Int64] = [:]) -> [FileItem] {
        (key == .name ? Self.roughly(items) : items).sorted { a, b in
            if key == .name, foldersOnTop, a.isFolder != b.isFolder { return a.isFolder }
            let result = compare(a, b, measured)
            if result != .orderedSame {
                return ascending ? result == .orderedAscending : result == .orderedDescending
            }
            let byName = a.name.localizedStandardCompare(b.name)
            if byName != .orderedSame { return byName == .orderedAscending }
            return a.url.lastPathComponent < b.url.lastPathComponent
        }
    }

    /// Comparing names by the rules of the Mac's language is slow. A rough order that costs little comes first,
    /// so that the exact comparison, which has the last word, finds almost everything in place.
    private static func roughly(_ items: [FileItem]) -> [FileItem] {
        guard items.count > 500 else { return items }
        let keys = items.map { roughKey($0.name) }
        return items.indices.sorted { keys[$0].lexicographicallyPrecedes(keys[$1]) }.map { items[$0] }
    }

    /// Small letters, and numbers by their value: the number of digits goes before them.
    private static func roughKey(_ name: String) -> [UInt8] {
        var key: [UInt8] = [], digits = 0
        key.reserveCapacity(name.utf8.count + 4)
        for byte in name.utf8 {
            if byte >= 48, byte <= 57 {
                if digits == 0 { key.append(48) }
                digits += 1
                key[key.count - digits] = 48 + UInt8(min(digits, 9))
                key.append(byte)
            } else {
                digits = 0
                key.append(byte >= 65 && byte <= 90 ? byte + 32 : byte)
            }
        }
        return key
    }

    private func compare(_ a: FileItem, _ b: FileItem, _ measured: [String: Int64]) -> ComparisonResult {
        func size(_ item: FileItem) -> Int64 { item.size ?? measured[item.url.path] ?? -1 }
        return switch key {
        case .name: a.name.localizedStandardCompare(b.name)
        case .modified: order(a.modified ?? .distantPast, b.modified ?? .distantPast)
        case .size: order(size(a), size(b))
        case .kind: a.kind.localizedStandardCompare(b.kind)
        }
    }

    private func order<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame
    }
}
