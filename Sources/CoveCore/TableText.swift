import Foundation

/// The cells of a CSV or TSV text. It knows where each cell stands, so that changing one leaves everything else exactly as it is.
public struct TableText: Sendable {
    /// Puts a text in place of a part of the old one.
    public struct Change: Sendable, Equatable {
        public let range: NSRange, text: String
    }

    public let separator: Character
    /// The most cells in one row.
    public let width: Int
    /// The first row tells what is in the columns.
    public let looksTitled: Bool

    private let units: [UInt16]
    /// Where the cells start and end, with their quotes. All rows one after the other.
    private let starts: [Int32], ends: [Int32]
    /// The first cell of each row, and where the row starts. One more than there are rows.
    private let firsts: [Int32], lines: [Int32]

    private static let quote: UInt16 = 34, lineFeed: UInt16 = 10, carriageReturn: UInt16 = 13

    public static func isTable(_ url: URL) -> Bool { ["csv", "tsv", "tab"].contains(url.pathExtension.lowercased()) }

    public init(_ text: String, separator chosen: Character? = nil) {
        let units = Array(text.utf16)
        // Excel may say in the first line what separates the cells.
        var start = 0, told: UInt16?
        if units.count >= 5, units.starts(with: Array("sep=".utf16)), units.count == 5 || [Self.lineFeed, Self.carriageReturn].contains(units[5]) {
            told = units[4]
            start = min(6, units.count)
            if units.count > 6, units[5] == Self.carriageReturn, units[6] == Self.lineFeed { start = 7 }
        }
        let mark = chosen?.utf16.first ?? told ?? Self.guess(units, from: start)
        let cells = Self.read(units, from: start, separator: mark, rows: .max)
        self.units = units
        separator = Unicode.Scalar(mark).map(Character.init) ?? ","
        (starts, ends, firsts, lines) = cells
        width = zip(cells.firsts, cells.firsts.dropFirst()).reduce(0) { max($0, Int($1.1 - $1.0)) }
        looksTitled = Self.looksTitled(units, cells)
    }

    public var count: Int { firsts.count - 1 }

    private typealias Cells = (starts: [Int32], ends: [Int32], firsts: [Int32], lines: [Int32])

    private static func read(_ units: [UInt16], from start: Int, separator: UInt16, rows: Int) -> Cells {
        var starts: [Int32] = [], ends: [Int32] = [], firsts: [Int32] = [0], lines: [Int32] = [Int32(start)]
        units.withUnsafeBufferPointer { units in
            let end = units.count
            var index = start
            while index < end, firsts.count <= rows {
                // One cell. Only a quote at its very start holds separators and line ends together.
                starts.append(Int32(index))
                if units[index] == quote {
                    index += 1
                    while index < end {
                        if units[index] == quote {
                            guard index + 1 < end, units[index + 1] == quote else { index += 1; break }
                            index += 1
                        }
                        index += 1
                    }
                }
                while index < end, units[index] != separator, units[index] != lineFeed, units[index] != carriageReturn { index += 1 }
                ends.append(Int32(index))
                guard index < end else { break }
                if units[index] == separator {
                    index += 1
                    // The text ends right after a separator: one more empty cell.
                    if index == end { starts.append(Int32(index)); ends.append(Int32(index)) }
                    continue
                }
                index += units[index] == carriageReturn && index + 1 < end && units[index + 1] == lineFeed ? 2 : 1
                firsts.append(Int32(starts.count))
                lines.append(Int32(index))
            }
            if Int(firsts.last ?? 0) < starts.count {
                firsts.append(Int32(starts.count))
                lines.append(Int32(end))
            }
        }
        return (starts, ends, firsts, lines)
    }

    /// What separates the cells: whatever gives the most rows the same number of cells.
    private static func guess(_ units: [UInt16], from start: Int) -> UInt16 {
        var best: (mark: UInt16, rows: Int) = (44, 0)
        // With decimal commas both signs can fit. A comma is then the less likely one.
        for mark: UInt16 in [9, 59, 124, 44] {
            let firsts = read(units, from: start, separator: mark, rows: 50).firsts
            let widths = zip(firsts, firsts.dropFirst()).map { $1 - $0 }.filter { $0 > 1 }
            let rows = Dictionary(grouping: widths) { $0 }.values.map(\.count).max() ?? 0
            if rows > best.rows { best = (mark, rows) }
        }
        return best.mark
    }

    private static func looksTitled(_ units: [UInt16], _ cells: Cells) -> Bool {
        guard cells.firsts.count > 2 else { return false }
        let titles = (0..<Int(cells.firsts[1])).map { value(units, Int(cells.starts[$0]), Int(cells.ends[$0])).trimmingCharacters(in: .whitespaces) }
        return titles.allSatisfy { !$0.isEmpty && NumberStyle.plain.number($0) == nil } && Set(titles).count == titles.count
    }

    // MARK: Cells

    public func cells(in row: Int) -> Int { Int(firsts[row + 1] - firsts[row]) }

    private func place(_ row: Int, _ column: Int) -> Int? { column < cells(in: row) ? Int(firsts[row]) + column : nil }

    /// What a cell says, without quotes. Rows may be shorter than others.
    public func value(_ row: Int, _ column: Int, longest: Int = .max) -> String {
        guard let cell = place(row, column) else { return "" }
        let start = Int(starts[cell]), end = Int(ends[cell])
        return Self.value(units, start, end - start > longest ? start + longest : end)
    }

    private static func value(_ units: [UInt16], _ start: Int, _ end: Int) -> String {
        guard start < end, units[start] == quote else { return String(decoding: units[start..<end], as: UTF16.self) }
        var result: [UInt16] = [], index = start + 1, isInside = true
        result.reserveCapacity(end - start)
        while index < end {
            if isInside, units[index] == quote {
                if index + 1 < end, units[index + 1] == quote { result.append(quote); index += 2; continue }
                isInside = false
            } else { result.append(units[index]) }
            index += 1
        }
        return String(decoding: result, as: UTF16.self)
    }

    // MARK: Changes

    private func written(_ value: String, quoted: Bool) -> String {
        // Sign by sign, as reading does: with an accent on it, a comma is another letter to Swift.
        let signs = separator.unicodeScalars
        let needsQuotes = quoted || value.contains(where: \.isNewline) || value.unicodeScalars.contains { signs.contains($0) || $0 == "\"" || $0 == "\n" || $0 == "\r" } || value.first?.isWhitespace == true || value.last?.isWhitespace == true
        return needsQuotes ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"", options: .literal) + "\"" : value
    }

    /// A new value for one cell. Rows that are too short are filled up.
    public func changing(_ row: Int, _ column: Int, to value: String) -> Change? {
        guard row < count, column >= 0, value != self.value(row, column) else { return nil }
        if let cell = place(row, column) {
            let start = Int(starts[cell]), end = Int(ends[cell])
            // Without quotes, an empty last line would be no row any more, and "sep=" at the start is a word to Excel.
            let isLost = value.isEmpty && cells(in: row) == 1 && end == units.count || start == 0 && value.hasPrefix("sep=")
            return Change(range: NSRange(location: start, length: end - start), text: written(value, quoted: isLost || start < end && units[start] == Self.quote))
        }
        let end = Int(ends[Int(firsts[row + 1]) - 1])
        return Change(range: NSRange(location: end, length: 0), text: (end == units.count ? missingQuote : "") + String(repeating: separator, count: column - cells(in: row) + 1) + written(value, quoted: false))
    }

    /// The quote that the very last cell lacks at its end. Without it, whatever is added would become a part of that cell.
    private var missingQuote: String {
        guard let start = starts.last.map(Int.init), start < units.count, units[start] == Self.quote else { return "" }
        var index = start + 1
        while index < units.count {
            if units[index] == Self.quote {
                guard index + 1 < units.count, units[index + 1] == Self.quote else { return "" }
                index += 1
            }
            index += 1
        }
        return "\""
    }

    /// An empty row below another one.
    public func addingRow(below row: Int) -> Change? {
        guard row < count else { return nil }
        let content = Int(ends[Int(firsts[row + 1]) - 1]), next = Int(lines[row + 1]), empty = String(repeating: separator, count: max(width - 1, 0))
        // Line ends stay the way they are in this file.
        if next > content { return Change(range: NSRange(location: next, length: 0), text: empty + String(decoding: units[content..<next], as: UTF16.self)) }
        let end = row > 0 ? String(decoding: units[Int(ends[Int(firsts[row]) - 1])..<Int(lines[row])], as: UTF16.self) : "\n"
        // One column: an empty line at the very end would not count as a row.
        return Change(range: NSRange(location: next, length: 0), text: missingQuote + end + empty + (width == 1 ? end : ""))
    }

    /// Takes rows out, all in one change.
    public func deleting(_ rows: IndexSet) -> Change? {
        guard let first = rows.first, let last = rows.last, last < count else { return nil }
        var start = Int(lines[first])
        let end = Int(lines[last + 1])
        var kept: [UInt16] = []
        for row in first...last where !rows.contains(row) { kept += units[Int(lines[row])..<Int(lines[row + 1])] }
        // The last row may have no line end. Then the one before it goes.
        if last == count - 1, end == Int(ends[Int(firsts[count]) - 1]) {
            if !kept.isEmpty {
                if kept.last == Self.lineFeed { kept.removeLast() }
                if kept.last == Self.carriageReturn { kept.removeLast() }
            } else if first > 0 { start = Int(ends[Int(firsts[first]) - 1]) }
        }
        return Change(range: NSRange(location: start, length: end - start), text: String(decoding: kept, as: UTF16.self))
    }

    // MARK: Finding and sorting

    /// The rows in which a cell contains a text. Case and accents don't matter.
    public func rows(_ rows: [Int], containing text: String) -> [Int] {
        rows.filter { row in
            if Task.isCancelled { return false }
            return (0..<cells(in: row)).contains { value(row, $0).range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    /// Whether nearly all cells of a column are numbers or dates.
    public func numbers(in column: Int, of rows: [Int]) -> NumberStyle? {
        let values = rows.lazy.map { value($0, column, longest: 60) }.filter { !$0.isEmpty }.prefix(2000)
        let style = NumberStyle(Array(values), separator: separator), all = values.count
        guard all > 0 else { return nil }
        return values.count { style.number($0) != nil } * 10 >= all * 9 ? style : nil
    }

    /// The rows in the order of a column: numbers by size, dates by time, texts like file names. Empty cells come last.
    public func sorted(_ rows: [Int], by column: Int, ascending: Bool) -> [Int] {
        let style = numbers(in: column, of: rows)
        var empty: [Int] = [], filled: [(row: Int, number: Double?, text: String)] = []
        for row in rows {
            let text = value(row, column, longest: 1000)
            if text.isEmpty { empty.append(row) } else { filled.append((row, style?.number(text), text)) }
        }
        filled.sort { one, other in
            let order: ComparisonResult = switch (one.number, other.number) {
            case let (a?, b?) where a != b: a < b ? .orderedAscending : .orderedDescending
            case (_?, nil): .orderedAscending
            case (nil, _?): .orderedDescending
            default: one.text.localizedStandardCompare(other.text)
            }
            return order == .orderedSame ? one.row < other.row : (order == .orderedAscending) == ascending
        }
        return filled.map(\.row) + empty
    }
}

/// How the numbers of a column are written: 1,234.5 or 1.234,5.
public struct NumberStyle: Sendable, Equatable {
    var decimal: Character
    static let plain = NumberStyle(decimal: ".")

    init(decimal: Character) { self.decimal = decimal }

    /// Looks for a number that can only be read in one way.
    init(_ values: [String], separator: Character) {
        for value in values where Self.date(value) == nil {
            let marks = value.filter { $0 == "," || $0 == "." }
            guard let last = marks.last else { continue }
            let other: Character = last == "," ? "." : ","
            if marks.contains(other) { decimal = last; return }
            if marks.count > 1 { decimal = other; return }
            let digits = value.split(separator: last, omittingEmptySubsequences: false).last?.prefix { $0.isNumber }.count
            if digits != 3 { decimal = last; return }
        }
        // Where the comma is needed for the numbers, cells are separated by semicolons.
        decimal = separator == ";" ? "," : "."
    }

    /// 24.12.2026 or 2026-12-24, also with a time after it.
    private static func date(_ text: String) -> Double? {
        let day = text.prefix { $0.isNumber || $0 == "." || $0 == "-" }
        for (mark, order) in [(Character("."), [2, 1, 0]), ("-", [0, 1, 2])] {
            let parts = day.split(separator: mark, omittingEmptySubsequences: false)
            guard parts.count == 3, parts[order[0]].count == 4, let year = Int(parts[order[0]]), let month = Int(parts[order[1]]), let day = Int(parts[order[2]]),
                  (1...12).contains(month), (1...31).contains(day) else { continue }
            return Double(year * 10_000 + month * 100 + day)
        }
        return nil
    }

    func number(_ text: String) -> Double? {
        if let date = Self.date(text) { return date }
        // Currencies, percent signs and spaces around or in the number.
        var plain = ""
        for sign in text {
            if sign.isASCII, sign.isNumber || "+-.,eE".contains(sign) { plain.append(sign) }
            else if sign == "\u{2212}" { plain.append("-") }
            else if !(sign.isWhitespace || sign.isCurrencySymbol || sign == "%" || sign == "'" || sign == "’") { return nil }
        }
        guard plain.contains(where: \.isNumber) else { return nil }
        let halves = plain.split(separator: decimal, omittingEmptySubsequences: false)
        guard halves.count <= 2 else { return nil }
        let groups = halves[0].split(separator: decimal == "." ? "," : ".", omittingEmptySubsequences: false)
        guard groups.count == 1 || groups.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
        return Double(groups.joined() + (halves.count == 2 ? "." + halves[1] : ""))
    }
}
