import Foundation

/// Compares two texts line by line and puts the lines that belong together beside each other.
public struct LineCompare: Sendable {
    public enum State: Sendable { case same, changed, onlyLeft, onlyRight }
    /// Places in "left" and "right". Nil where the other text has a line more.
    public struct Row: Equatable, Sendable {
        public let left: Int?, right: Int?, state: State
        public init(left: Int?, right: Int?, state: State) { (self.left, self.right, self.state) = (left, right, state) }
    }

    public let left: [String], right: [String]
    public private(set) var rows: [Row] = []
    /// The first row of each place where the texts differ.
    public private(set) var changes: [Int] = []

    public init(_ a: String, _ b: String) {
        left = Self.lines(a)
        right = Self.lines(b)
        var numbers: [String: Int32] = [:]
        func number(_ line: String) -> Int32 { if let known = numbers[line] { return known }; let new = Int32(numbers.count); numbers[line] = new; return new }
        let a = left.map(number), b = right.map(number)
        var pairs: [(Int, Int)] = []
        Self.match(a, 0..<a.count, b, 0..<b.count, &pairs, depth: 0)
        pairs.append((a.count, b.count))
        var i = 0, j = 0
        for (x, y) in pairs {
            // Lines that were taken away and added at the same place are one change.
            let both = min(x - i, y - j)
            if x > i || y > j { changes.append(rows.count) }
            for step in 0..<both { rows.append(Row(left: i + step, right: j + step, state: .changed)) }
            for at in (i + both)..<max(x, i + both) { rows.append(Row(left: at, right: nil, state: .onlyLeft)) }
            for at in (j + both)..<max(y, j + both) { rows.append(Row(left: nil, right: at, state: .onlyRight)) }
            if x < a.count, y < b.count { rows.append(Row(left: x, right: y, state: .same)) }
            (i, j) = (x + 1, y + 1)
        }
    }

    /// The rows around the changes, with nil where some are left out.
    public func around(_ space: Int = 3) -> [Int?] {
        var result: [Int?] = [], last = -1
        for at in rows.indices where rows[at].state != .same {
            let end = min(rows.count - 1, at + space)
            // The one before may have brought these rows along already.
            guard last < end else { continue }
            for near in max(last + 1, at - space)...end {
                if near > last + 1 { result.append(nil) }
                result.append(near)
                last = near
            }
        }
        if last >= 0, last < rows.count - 1 { result.append(nil) }
        return result
    }

    private static func lines(_ text: String) -> [String] {
        var result: [String] = []
        text.enumerateLines { line, _ in result.append(line) }
        return result
    }

    /// Finds the lines both have in the same order. Lines that are there only once hold the rest in place.
    private static func match(_ a: [Int32], _ inA: Range<Int>, _ b: [Int32], _ inB: Range<Int>, _ pairs: inout [(Int, Int)], depth: Int) {
        var (i, j, x, y) = (inA.lowerBound, inB.lowerBound, inA.upperBound, inB.upperBound)
        while i < x, j < y, a[i] == b[j] { pairs.append((i, j)); i += 1; j += 1 }
        var tail = 0
        while i < x, j < y, a[x - 1] == b[y - 1] { x -= 1; y -= 1; tail += 1 }
        defer { for step in 0..<tail { pairs.append((x + step, y + step)) } }
        guard i < x, j < y else { return }

        var seen: [Int32: (a: Int, inA: Int, b: Int, inB: Int)] = [:]
        for at in i..<x { let old = seen[a[at]] ?? (0, 0, 0, 0); seen[a[at]] = (at, old.inA + 1, old.b, old.inB) }
        for at in j..<y { if let old = seen[b[at]] { seen[b[at]] = (old.a, old.inA, at, old.inB + 1) } }
        let once = seen.values.filter { $0.inA == 1 && $0.inB == 1 }.map { ($0.a, $0.b) }.sorted { $0.0 < $1.0 }
        if !once.isEmpty, depth < 200 {
            var (atA, atB) = (i, j)
            for (p, q) in rising(once) {
                match(a, atA..<p, b, atB..<q, &pairs, depth: depth + 1)
                pairs.append((p, q))
                (atA, atB) = (p + 1, q + 1)
            }
            return match(a, atA..<x, b, atB..<y, &pairs, depth: depth + 1)
        }
        // Without such lines: the longest row of common ones, if that doesn't take too long.
        let (n, m) = (x - i, y - j)
        guard n * m <= 4_000_000 else { return }
        var best = [Int32](repeating: 0, count: (n + 1) * (m + 1))
        for p in stride(from: n - 1, through: 0, by: -1) {
            for q in stride(from: m - 1, through: 0, by: -1) {
                best[p * (m + 1) + q] = a[i + p] == b[j + q] ? best[(p + 1) * (m + 1) + q + 1] + 1 : max(best[(p + 1) * (m + 1) + q], best[p * (m + 1) + q + 1])
            }
        }
        var (p, q) = (0, 0)
        while p < n, q < m {
            if a[i + p] == b[j + q] { pairs.append((i + p, j + q)); p += 1; q += 1 }
            else if best[(p + 1) * (m + 1) + q] >= best[p * (m + 1) + q + 1] { p += 1 } else { q += 1 }
        }
    }

    /// The most pairs whose second places also rise.
    private static func rising(_ pairs: [(Int, Int)]) -> [(Int, Int)] {
        var ends: [Int] = [], before = [Int](repeating: -1, count: pairs.count)
        for at in pairs.indices {
            var low = 0, high = ends.count
            while low < high { let middle = (low + high) / 2; if pairs[ends[middle]].1 < pairs[at].1 { low = middle + 1 } else { high = middle } }
            if low > 0 { before[at] = ends[low - 1] }
            if low == ends.count { ends.append(at) } else { ends[low] = at }
        }
        var result: [(Int, Int)] = [], at = ends.last ?? -1
        while at >= 0 { result.append(pairs[at]); at = before[at] }
        return result.reversed()
    }

    /// The part in the middle in which two lines differ.
    public static func difference(_ a: String, _ b: String) -> (left: NSRange, right: NSRange) {
        let a = Array(a), b = Array(b)
        var start = 0, end = 0
        while start < min(a.count, b.count), a[start] == b[start] { start += 1 }
        while end < min(a.count, b.count) - start, a[a.count - 1 - end] == b[b.count - 1 - end] { end += 1 }
        func range(_ line: [Character]) -> NSRange {
            NSRange(location: String(line[..<start]).utf16.count, length: String(line[start..<(line.count - end)]).utf16.count)
        }
        return (range(a), range(b))
    }
}
