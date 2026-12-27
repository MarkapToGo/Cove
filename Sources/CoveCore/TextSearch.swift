import Foundation

/// Finds words inside text files. Upper case does not matter. Files that are no text are passed over.
public struct TextSearch: Sendable {
    public struct Hit: Equatable, Sendable {
        /// Counted from 1.
        public let line: Int
        /// The line, or the part of a long one around the words.
        public let text: String
    }
    /// Larger files are rarely written by people, and take long to read.
    public static let largest = 32_000_000

    public let words: String
    /// Plain words are looked for in the bytes, which is many times faster than reading letters.
    private let bytes: [UInt8]?

    public init?(_ words: String) {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return nil }
        self.words = words
        bytes = words.utf8.allSatisfy { $0 < 128 } ? Array(words.lowercased().utf8) : nil
    }

    /// The lines with the words in them, and how many there are altogether. Blocking.
    public func hits(in url: URL, most: Int = 20) -> (lines: [Hit], count: Int) {
        var info = stat()
        // Reading a file that is only in the cloud would download it.
        guard lstat(url.path(percentEncoded: false), &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_flags & UInt32(SF_DATALESS) == 0,
              info.st_size > 0, info.st_size <= Self.largest, let data = try? Data(contentsOf: url) else { return ([], 0) }
        return hits(in: data, most: most)
    }

    func hits(in data: Data, most: Int = 20) -> (lines: [Hit], count: Int) {
        let isWide = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        if !isWide, data.prefix(8000).contains(0) { return ([], 0) }
        guard let bytes, !isWide else { return hits(in: (try? TextFile(data))?.text ?? String(decoding: data, as: UTF8.self), most: most) }
        return data.withUnsafeBytes { search($0.bindMemory(to: UInt8.self), bytes, most) }
    }

    private func search(_ all: UnsafeBufferPointer<UInt8>, _ wanted: [UInt8], _ most: Int) -> (lines: [Hit], count: Int) {
        let size = all.count, length = wanted.count
        guard size >= length, let start = all.baseAddress else { return ([], 0) }
        func isSame(_ at: Int) -> Bool {
            for step in 0..<length {
                let now = start[at + step]
                if (now >= 65 && now <= 90 ? now | 32 : now) != wanted[step] { return false }
            }
            return true
        }
        let low = wanted[0], high = low >= 97 && low <= 122 ? low & ~32 : low
        var hits: [Hit] = [], count = 0, line = 1, lineStart = 0, at = 0
        while at <= size - length {
            let now = start[at]
            if now == 10 || now == 13 && !(at + 1 < size && start[at + 1] == 10) { line += 1; lineStart = at + 1; at += 1; continue }
            guard now == low || now == high, isSame(at) else { at += 1; continue }
            count += 1
            var end = at + length
            while end < size, start[end] != 10, start[end] != 13 { end += 1 }
            if hits.count < most { hits.append(Hit(line: line, text: Self.shown(all, lineStart, at, end))) }
            // One for each line.
            at = end
        }
        return (hits, count)
    }

    private static func shown(_ all: UnsafeBufferPointer<UInt8>, _ from: Int, _ at: Int, _ to: Int) -> String {
        var start = max(from, at - 60), end = min(to, at + 200)
        // Never in the middle of a letter.
        while start > from, all[start] & 0xC0 == 0x80 { start -= 1 }
        while end < to, all[end] & 0xC0 == 0x80 { end += 1 }
        return (start > from ? "…" : "") + String(decoding: all[start..<end], as: UTF8.self).trimmingCharacters(in: .whitespaces) + (end < to ? "…" : "")
    }

    private func hits(in text: String, most: Int) -> (lines: [Hit], count: Int) {
        var hits: [Hit] = [], count = 0, number = 0
        text.enumerateLines { line, _ in
            number += 1
            guard let place = line.range(of: words, options: .caseInsensitive) else { return }
            count += 1
            guard hits.count < most else { return }
            let start = line.index(place.lowerBound, offsetBy: -60, limitedBy: line.startIndex) ?? line.startIndex, end = line.index(place.lowerBound, offsetBy: 200, limitedBy: line.endIndex) ?? line.endIndex
            hits.append(Hit(line: number, text: (start > line.startIndex ? "…" : "") + line[start..<end].trimmingCharacters(in: .whitespaces) + (end < line.endIndex ? "…" : "")))
        }
        return (hits, count)
    }
}
