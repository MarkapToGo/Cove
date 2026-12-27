import Foundation

/// Where each line of a text starts, to get from a place to its line quickly. A line end at the very end begins one more, empty line.
public struct LineIndex: Sendable, Equatable {
    /// In UTF-16 units, like the ranges of text views.
    public private(set) var starts: [Int] = [0]
    public var count: Int { starts.count }

    public init(_ text: String) {
        var place = 0, afterReturn = false
        for unit in text.utf16 {
            place += 1
            switch unit {
            case 0x0A where afterReturn: starts[starts.count - 1] = place
            case 0x0A, 0x0D, 0x2029: starts.append(place)
            default: break
            }
            afterReturn = unit == 0x0D
        }
    }

    /// The line a place is in, counted from 1.
    public func line(at place: Int) -> Int {
        var low = 0, high = starts.count
        while high - low > 1 {
            let middle = (low + high) / 2
            if starts[middle] <= place { low = middle } else { high = middle }
        }
        return low + 1
    }
}
