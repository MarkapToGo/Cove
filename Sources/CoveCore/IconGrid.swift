import CoreGraphics
import Foundation

/// Where icons go: equal cells in rows, spread over the full width. Pure arithmetic, so a folder with
/// 20,000 files costs no more to lay out than one with ten.
public struct IconGrid: Sendable, Equatable {
    public enum Direction: Sendable { case left, right, up, down }

    public let count: Int
    public let columns: Int
    public let cell: CGSize
    private let step: CGFloat
    public static let margin: CGFloat = 12

    public init(count: Int, width: CGFloat, cell: CGSize) {
        self.count = count
        self.cell = cell
        let usable = max(cell.width, width - 2 * Self.margin)
        columns = max(1, Int(usable / cell.width))
        step = usable / CGFloat(columns)
    }

    public var height: CGFloat { 2 * Self.margin + CGFloat((count + columns - 1) / columns) * cell.height }

    public func frame(_ index: Int) -> CGRect {
        let x = Self.margin + CGFloat(index % columns) * step + (step - cell.width) / 2
        return CGRect(x: x.rounded(), y: Self.margin + CGFloat(index / columns) * cell.height, width: cell.width, height: cell.height)
    }

    /// All cells in the rows that touch the area.
    public func indexes(in area: CGRect) -> Range<Int> {
        guard count > 0, area.maxY > Self.margin else { return 0..<0 }
        let first = max(0, Int((area.minY - Self.margin) / cell.height)) * columns
        let last = (Int((area.maxY - Self.margin) / cell.height) + 1) * columns
        return min(first, count)..<min(max(first, last), count)
    }

    /// Where an arrow key leads. Stays put at the edges.
    public func next(from index: Int, _ direction: Direction) -> Int {
        switch direction {
        case .left: return max(0, index - 1)
        case .right: return min(count - 1, index + 1)
        case .up: return index < columns ? index : index - columns
        case .down:
            if index + columns < count { return index + columns }
            // Below may be a shorter last row: go to its end.
            return index / columns < (count - 1) / columns ? count - 1 : index
        }
    }
}

/// Jumps to a name while it is being typed. A pause starts over.
public struct TypeSelect: Sendable {
    private var typed = ""
    private var last = Date.distantPast
    static let pause: TimeInterval = 1

    public init() {}

    public func isTyping(at now: Date = .now) -> Bool { !typed.isEmpty && now.timeIntervalSince(last) < Self.pause }

    /// Adds what was typed and returns the best match among the names.
    public mutating func type(_ letters: String, in names: [String], at now: Date = .now) -> Int? {
        typed = isTyping(at: now) ? typed + letters : letters
        last = now
        let typed = typed
        if let exact = names.firstIndex(where: { $0.range(of: typed, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil }) {
            return exact
        }
        // Nothing starts with it: take the name that would come next in the alphabet, like Finder.
        return names.indices
            .filter { names[$0].localizedStandardCompare(typed) == .orderedDescending }
            .min { names[$0].localizedStandardCompare(names[$1]) == .orderedAscending }
    }
}
