import Foundation

/// Which folders are used, and how much. Every visit counts one point, and points fade: after a week, half is left.
/// So a folder of today can stand beside one that is used every day, and what is no longer used goes by itself.
public struct FolderUse: Sendable, Equatable {
    public struct Record: Sendable, Equatable {
        public var points: Double
        public var last: Date
    }

    public private(set) var records: [String: Record] = [:]
    /// The latest visit, and what was known before it.
    private var latest: (path: String, before: Record?)?
    private static let halfLife: TimeInterval = 7 * 86_400, passing: TimeInterval = 2, limit = 200

    public init() {}

    public static func == (a: Self, b: Self) -> Bool { a.records == b.records }

    /// As kept in the settings: points and seconds for each path.
    public init(saved: [String: [Double]]) {
        for (path, values) in saved where values.count == 2 { records[path] = Record(points: values[0], last: Date(timeIntervalSinceReferenceDate: values[1])) }
    }

    public var saved: [String: [Double]] { records.mapValues { [$0.points, $0.last.timeIntervalSinceReferenceDate] } }

    public mutating func visit(_ path: String, at now: Date = .now) {
        if let latest, latest.path == path { records[path]?.last = now; return }
        // Folders that were only opened on the way to one inside them don't count.
        if let latest, let record = records[latest.path], now.timeIntervalSince(record.last) < Self.passing, path.hasPrefix(latest.path == "/" ? "/" : latest.path + "/") {
            records[latest.path] = latest.before
        }
        latest = (path, records[path])
        records[path] = Record(points: points(path, at: now) + 1, last: now)
        if records.count > Self.limit, let least = records.keys.min(by: { points($0, at: now) < points($1, at: now) }) { records[least] = nil }
    }

    public mutating func forget(_ path: String) {
        records[path] = nil
        if latest?.path == path { latest = nil }
    }

    public func points(_ path: String, at now: Date = .now) -> Double {
        guard let record = records[path] else { return 0 }
        return record.points * pow(0.5, max(0, now.timeIntervalSince(record.last)) / Self.halfLife)
    }

    /// The most used ones first. The two opened last are always among them.
    public func best(_ count: Int, at now: Date = .now, where fits: (String) -> Bool) -> [String] {
        var byDate: [String] = [], byPoints: [String] = []
        for path in records.keys.sorted(by: { (records[$0]!.last, $1) > (records[$1]!.last, $0) }) where byDate.count < min(2, count) && fits(path) { byDate.append(path) }
        let ranked = records.keys.map { ($0, points($0, at: now)) }.sorted { ($0.1, $1.0) > ($1.1, $0.0) }.map(\.0)
        for path in ranked where byDate.count + byPoints.count < count && !byDate.contains(path) && fits(path) { byPoints.append(path) }
        let chosen = Set(byDate + byPoints)
        return ranked.filter(chosen.contains)
    }
}

/// An order the user made, for things that come and go, such as disks.
public enum Order {
    /// The order, with everything else put behind the one it usually follows.
    public static func merge(_ order: [String], with usual: [String]) -> [String] {
        var result = order
        for (index, name) in usual.enumerated() where !result.contains(name) {
            let place = index == 0 ? nil : result.firstIndex(of: usual[index - 1])
            result.insert(name, at: place.map { $0 + 1 } ?? 0)
        }
        return result
    }

    /// Takes one out and puts it before another. Without another it goes to the end.
    public static func move(_ name: String, before next: String?, in order: [String]) -> [String] {
        guard name != next else { return order }
        var result = order.filter { $0 != name }
        result.insert(name, at: next.flatMap(result.firstIndex) ?? result.count)
        return result
    }
}
