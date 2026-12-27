import Foundation

/// Works out new names for many files at once. File endings stay as they are.
public enum BatchRename: Sendable, Equatable {
    case replace(String, with: String)
    case add(before: String, after: String)
    case number(name: String, start: Int)

    public func newNames(for items: [(name: String, isFolder: Bool)]) -> [String] {
        // Any number can be typed. Counting on from it must not go past the largest one there is.
        var rule = self
        if case .number(let name, let start) = self { rule = .number(name: name, start: min(max(start, -Int.max / 2), Int.max / 2)) }
        let digits: Int
        if case .number(_, let start) = rule { digits = String(max(0, start + items.count - 1)).count } else { digits = 0 }
        return items.enumerated().map { index, item in
            let name = item.name as NSString
            let ending = item.isFolder ? "" : name.pathExtension
            let stem = ending.isEmpty ? item.name : name.deletingPathExtension
            let changed: String
            switch rule {
            case .replace(let find, let replacement):
                changed = find.isEmpty ? stem : stem.replacingOccurrences(of: find, with: replacement, options: .caseInsensitive)
            case .add(let before, let after): changed = before + stem + after
            case .number(let base, let start):
                let number = String(start + index)
                let padded = String(repeating: "0", count: max(0, digits - number.count)) + number
                changed = base.isEmpty ? padded : "\(base) \(padded)"
            }
            return ending.isEmpty ? changed : "\(changed).\(ending)"
        }
    }
}
