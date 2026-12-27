import Foundation

/// The entries of a settings file: JSON and its relatives, plist, XML, and files with sections and lines.
/// It knows where each value stands, so that changing one leaves everything else exactly as it is, comments included.
public struct TreeText: Sendable {
    public enum Kind: UInt8, Sendable { case object, list, text, number, word, date, data }

    /// How the text is written.
    enum Format: Sendable { case json, relaxed, lines, toml, plist, xml }

    struct Entry: Sendable {
        var kind: Kind
        /// Where the name and the value stand in the text. Empty for entries of a list.
        var name: Range<Int32>, value: Range<Int32>
        /// Entries are linked, as sections can be continued later in the file.
        var first: Int32 = -1, last: Int32 = -1, next: Int32 = -1, count: Int32 = 0
    }

    let format: Format, ending: String
    let units: [UInt16]
    let entries: [Entry]
    /// The line that could not be read.
    public let badLine: Int?

    private static let relaxed: Set<String> = ["json5", "jsonc", "snbt", "mcmeta", "hjson"], strict: Set<String> = ["json", "jsonl", "ndjson", "geojson", "webmanifest"]
    private static let lined: Set<String> = ["ini", "cfg", "conf", "config", "cnf", "properties"], lists: Set<String> = ["plist", "entitlements", "xcprivacy", "stringsdict", "mobileconfig"]

    public static func isTree(_ url: URL) -> Bool {
        let ending = url.pathExtension.lowercased()
        return ending == "toml" || relaxed.contains(ending) || strict.contains(ending) || lined.contains(ending) || lists.contains(ending)
    }

    public init(_ text: String, ending: String) {
        let units = Array(text.utf16), ending = ending.lowercased()
        self.units = units
        self.ending = ending
        // The start tells more than the ending: ".config" can be anything.
        var start = 0
        while start < units.count {
            if units[start] <= 32 || units[start] == 0xFEFF { start += 1 }
            else if units[start] == 35 || units[start] == 47 && start + 1 < units.count && units[start + 1] == 47 { while start < units.count, units[start] != 10, units[start] != 13 { start += 1 } }
            else { break }
        }
        let sign = start < units.count ? units[start] : 0
        var format: Format = Self.lists.contains(ending) ? .plist : Self.strict.contains(ending) ? .json : Self.relaxed.contains(ending) ? .relaxed : ending == "toml" ? .toml : .lines
        if format == .lines, sign == 60 { format = .xml } else if format == .lines, sign == 123 { format = .relaxed }
        var reader = TreeReader(units, format, isMany: ["jsonl", "ndjson"].contains(ending), goesOn: ending == "properties")
        reader.read()
        self.format = format
        entries = reader.entries
        badLine = reader.bad.map { bad in units[..<min(bad, units.count)].reduce(1) { $0 + ($1 == 10 ? 1 : 0) } }
    }

    // MARK: Looking

    /// The entry that holds all others.
    public static let root = 0
    public var count: Int { entries.count }
    public func kind(_ entry: Int) -> Kind { entries[entry].kind }
    public func size(_ entry: Int) -> Int { Int(entries[entry].count) }
    public func holds(_ entry: Int) -> Bool { [.object, .list].contains(entries[entry].kind) }

    public func children(of entry: Int) -> [Int] {
        var result: [Int] = [], next = entries[entry].first
        result.reserveCapacity(Int(entries[entry].count))
        while next >= 0 { result.append(Int(next)); next = entries[Int(next)].next }
        return result
    }

    /// Nil in a list, where the place counts.
    public func name(_ entry: Int) -> String? {
        let name = entries[entry].name
        return name.lowerBound < 0 ? nil : decoded(name)
    }

    public func value(_ entry: Int, longest: Int = .max) -> String {
        guard !holds(entry) else { return "" }
        let place = entries[entry].value
        return decoded(place.count > longest ? place.lowerBound..<place.lowerBound + Int32(longest) : place)
    }

    /// All entries with a text in their name or value, together with everything they are in.
    public func search(_ text: String) -> (found: Set<Int>, shown: Set<Int>) {
        var found: Set<Int> = [], shown: Set<Int> = []
        func look(_ entry: Int) -> Bool {
            var isShown = false
            var next = entries[entry].first
            while next >= 0, !Task.isCancelled {
                let child = Int(next)
                let fits = [name(child) ?? "", value(child)].contains { $0.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
                if fits { found.insert(child) }
                let inside = look(child)
                if fits || inside { shown.insert(child); isShown = true }
                next = entries[child].next
            }
            return isShown
        }
        _ = look(Self.root)
        return (found, shown)
    }

    // MARK: Changing

    /// A new value, written like the old one. Nil if it does not fit: a number stays a number.
    public func changing(_ entry: Int, to value: String) -> TableText.Change? {
        guard entries.indices.contains(entry), !holds(entry), entries[entry].kind != .data, value != self.value(entry) else { return nil }
        let place = entries[entry].value, old = String(decoding: units[Int(place.lowerBound)..<Int(place.upperBound)], as: UTF16.self)
        guard let text = written(value, like: old, entries[entry].kind) else { return nil }
        // Some values fit in their place but mean something else there, such as a bracket at the end of a line.
        let (change, new) = after(Int(place.lowerBound)..<Int(place.upperBound), text)
        guard badLine == nil, new.badLine == nil else { return nil }
        // Without its text, an entry that is nothing else is gone.
        if value.isEmpty, new.count == count - 1 { return change }
        return new.count == count && zip(entries, new.entries).allSatisfy({ $0.first == $1.first && $0.next == $1.next }) ? change : nil
    }

    private func written(_ value: String, like old: String, _ kind: Kind) -> String? {
        switch format {
        case .plist, .xml:
            switch kind {
            case .word:
                guard ["true", "false"].contains(value) else { return nil }
                return "<\(value)/>"
            case .number: guard value.wholeMatch(of: /[+-]?(\d+(\.\d+)?([eE][+-]?\d+)?|0x[0-9a-fA-F]+)/) != nil, old.contains(".") || Double(value).map({ $0 == $0.rounded() }) != false else { return nil }
            case .date: guard value.wholeMatch(of: /\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ/) != nil else { return nil }
            case .data, .object, .list: return nil
            case .text: break
            }
            return value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        case .lines:
            // The rest of the line, just as it is.
            guard !value.contains(where: \.isNewline), value.trimmingCharacters(in: .whitespaces) == value else { return nil }
            if let quote = Self.quote(old) { return value.contains(quote) ? nil : "\(quote)\(value)\(quote)" }
            // A single backslash at the end would take the next line along.
            if ending == "properties", value.reversed().prefix(while: { $0 == "\\" }).count % 2 == 1 { return nil }
            return value
        case .json, .relaxed, .toml:
            switch kind {
            case .word:
                let words = format == .toml ? ["true", "false"] : ["true", "false", "null"]
                return words.contains(value) ? value : nil
            case .number:
                let fits = format == .json ? value.wholeMatch(of: /-?(0|[1-9]\d*)(\.\d+)?([eE][+-]?\d+)?/) != nil : TreeReader.isNumber(Array(value.utf16))
                // Minecraft tells with a letter at the end what kind of number it is.
                if fits, let letter = old.last, letter.isLetter, "bBsSlLfFdD".contains(letter), !old.lowercased().hasPrefix("0x"), value.last?.isNumber == true { return value + String(letter) }
                return fits ? value : nil
            case .date: return value.wholeMatch(of: /[\d:.TZtz +\-]+/) != nil && value.contains(where: \.isNumber) ? value : nil
            case .data, .object, .list: return nil
            case .text: break
            }
            let long = ["\"\"\"", "'''"].first { format == .toml && old.count >= 6 && old.hasPrefix($0) && old.hasSuffix($0) }
            if long == "'''" { return value.contains("'''") ? nil : "'''\(value)'''" }
            if let long { return long + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + long }
            // Without escapes, single quotes in TOML can hold nearly everything.
            if format == .toml, old.hasPrefix("'"), !value.contains("'"), !value.contains(where: \.isNewline) { return "'\(value)'" }
            var quote = Self.quote(old)
            if quote == nil {
                if format == .relaxed, value.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_+.\-]*/) != nil, !["true", "false", "null"].contains(value) { return value }
                quote = "\""
            }
            if format == .toml { quote = "\"" }
            var result = ""
            for sign in value.unicodeScalars {
                switch sign {
                case "\\": result += "\\\\"
                case "\n": result += "\\n"
                case "\r": result += "\\r"
                case "\t": result += "\\t"
                case "\"" where quote == "\"": result += "\\\""
                case "'" where quote == "'": result += "\\'"
                case _ where sign.value < 32: result += "\\u" + String(format: "%04x", sign.value)
                default: result.unicodeScalars.append(sign)
                }
            }
            return "\(quote ?? "\"")\(result)\(quote ?? "\"")"
        }
    }

    static func quote(_ text: String) -> Character? {
        guard text.count >= 2, let first = text.first, first == "\"" || first == "'", text.last == first else { return nil }
        return first
    }

    // MARK: What the signs mean

    private func decoded(_ place: Range<Int32>) -> String {
        let start = Int(place.lowerBound), end = Int(place.upperBound)
        guard start < end else { return "" }
        let raw = units[start..<end]
        switch format {
        case .plist, .xml: return Self.withoutTags(raw)
        case .lines:
            let text = String(decoding: raw, as: UTF16.self)
            return Self.quote(text) == nil ? text : String(text.dropFirst().dropLast())
        case .json, .relaxed, .toml:
            guard let quote = raw.first, quote == 34 || quote == 39 else { return String(decoding: raw, as: UTF16.self) }
            if format == .toml, raw.count >= 6, raw.prefix(3).allSatisfy({ $0 == quote }) {
                var body = raw.dropFirst(3)
                if body.suffix(3).allSatisfy({ $0 == quote }) { body = body.dropLast(3) }
                if body.first == 10 { body = body.dropFirst() } else if body.starts(with: [13, 10]) { body = body.dropFirst(2) }
                return quote == 39 ? String(decoding: body, as: UTF16.self) : Self.unescaped(body)
            }
            // Cut texts have no quote at their end.
            let body = raw.count > 1 && raw.last == quote ? raw.dropFirst().dropLast() : raw.dropFirst()
            return format == .toml && quote == 39 ? String(decoding: body, as: UTF16.self) : Self.unescaped(body)
        }
    }

    private static func unescaped(_ body: ArraySlice<UInt16>) -> String {
        guard body.contains(92) else { return String(decoding: body, as: UTF16.self) }
        var result: [UInt16] = [], index = body.startIndex
        result.reserveCapacity(body.count)
        while index < body.endIndex {
            guard body[index] == 92, index + 1 < body.endIndex else { result.append(body[index]); index += 1; continue }
            let sign = body[index + 1]
            index += 2
            switch sign {
            case 110: result.append(10)
            case 114: result.append(13)
            case 116: result.append(9)
            case 98: result.append(8)
            case 102: result.append(12)
            case 10: break
            case 13: if index < body.endIndex, body[index] == 10 { index += 1 }
            case 117, 120, 85:
                let length = sign == 117 ? 4 : sign == 120 ? 2 : 8
                if index + length <= body.endIndex, let code = UInt32(String(decoding: body[index..<index + length], as: UTF16.self), radix: 16) {
                    if code > 0xFFFF { if let scalar = Unicode.Scalar(code) { result += Array(String(scalar).utf16) } } else { result.append(UInt16(code)) }
                    index += length
                } else { result.append(sign) }
            default: result.append(sign)
            }
        }
        return String(decoding: result, as: UTF16.self)
    }

    private static func withoutTags(_ raw: ArraySlice<UInt16>) -> String {
        var text = String(decoding: raw, as: UTF16.self)
        if text.hasPrefix("<![CDATA["), text.hasSuffix("]]>") { return String(text.dropFirst(9).dropLast(3)) }
        if let word = text.wholeMatch(of: /<(true|false)\s*\/>/) { return String(word.1) }
        guard text.contains("&") else { return text }
        text = text.replacing(/&#(x?)([0-9a-fA-F]+);/) { match in UInt32(match.2, radix: match.1.isEmpty ? 10 : 16).flatMap(Unicode.Scalar.init).map(String.init) ?? String(match.0) }
        for (name, sign) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&amp;", "&")] { text = text.replacingOccurrences(of: name, with: sign) }
        return text
    }
}

/// Finds the entries. Stops at the first place that makes no sense.
struct TreeReader {
    let units: [UInt16], format: TreeText.Format, isMany: Bool
    /// A backslash at the end of a line goes on in the next one. Elsewhere it is just the end of a path.
    let goesOn: Bool
    var entries: [TreeText.Entry] = [.init(kind: .object, name: -1 ..< -1, value: 0..<0)]
    var bad: Int?
    private var at = 0
    /// Threads in the background have little room. No real file goes this deep.
    private static let deepest = 120
    /// The same for "a.b.c": every part is a level.
    private static let longestName = 40

    init(_ units: [UInt16], _ format: TreeText.Format, isMany: Bool, goesOn: Bool = false) { self.units = units; self.format = format; self.isMany = isMany; self.goesOn = goesOn }

    mutating func read() {
        if units.first == 0xFEFF { at = 1 }
        do {
            switch format {
            case .json, .relaxed: try readJSON()
            case .lines, .toml: try readLines()
            case .plist, .xml: try readTags()
            }
        } catch { bad = at }
    }

    private struct Unreadable: Error {}
    private typealias Name = Range<Int32>
    private static let noName: Name = -1 ..< -1

    private func sign(_ offset: Int = 0) -> UInt16 { at + offset < units.count ? units[at + offset] : 0 }
    private var isEnd: Bool { at >= units.count }
    private func range(_ start: Int, _ end: Int) -> Name { Int32(start)..<Int32(max(start, end)) }

    @discardableResult private mutating func add(_ kind: TreeText.Kind, _ name: Name, _ value: Name, to parent: Int) -> Int {
        let new = entries.count
        entries.append(.init(kind: kind, name: name, value: value))
        if entries[parent].last >= 0 { entries[Int(entries[parent].last)].next = Int32(new) } else { entries[parent].first = Int32(new) }
        entries[parent].last = Int32(new)
        entries[parent].count += 1
        return new
    }

    // MARK: JSON and its relatives

    /// Goes to the next sign that means something. Commas are only looked at where they matter.
    private mutating func skip(commas: Bool = false) throws {
        while at < units.count {
            let now = units[at]
            if now <= 32 || now == 0xFEFF || now == 0xA0 || commas && now == 44 { at += 1 }
            else if now == 47, sign(1) == 47 { skipLine() }
            else if now == 35 { skipLine() }
            else if now == 47, sign(1) == 42 {
                at += 2
                while !(sign() == 42 && sign(1) == 47) { if isEnd { throw Unreadable() }; at += 1 }
                at += 2
            } else { return }
        }
    }

    private mutating func skipLine() { while at < units.count, units[at] != 10, units[at] != 13 { at += 1 } }

    private mutating func readJSON() throws {
        try skip()
        // An empty file has no entries, and nothing wrong either.
        if isEnd { return }
        if isMany {
            entries[0].kind = .list
            while !isEnd { try readValue(Self.noName, in: 0, depth: 0); try skip() }
            return
        }
        switch sign() {
        case 123: let start = at; at += 1; try readObject(0, depth: 0); entries[0].value = range(start, at)
        case 91: let start = at; at += 1; entries[0].kind = .list; try readList(0, depth: 0); entries[0].value = range(start, at)
        default: try readValue(Self.noName, in: 0, depth: 0)
        }
        try skip()
        if !isEnd { throw Unreadable() }
    }

    private mutating func readValue(_ name: Name, in parent: Int, depth: Int) throws {
        guard depth < Self.deepest else { throw Unreadable() }
        let start = at
        switch sign() {
        case 123:
            at += 1
            let new = add(.object, name, range(start, start), to: parent)
            try readObject(new, depth: depth + 1)
            entries[new].value = range(start, at)
        case 91:
            at += 1
            let new = add(.list, name, range(start, start), to: parent)
            try readList(new, depth: depth + 1)
            entries[new].value = range(start, at)
        case 34, 39:
            try readQuoted()
            add(.text, name, range(start, at), to: parent)
        default:
            readBare()
            guard at > start else { throw Unreadable() }
            guard let kind = kind(units[start..<at]) else { at = start; throw Unreadable() }
            add(kind, name, range(start, at), to: parent)
        }
    }

    private mutating func readObject(_ entry: Int, depth: Int) throws {
        while true {
            try skip(commas: true)
            if isEnd { throw Unreadable() }
            if sign() == 125 { at += 1; return }
            let start = at
            if sign() == 34 || sign() == 39 { try readQuoted() } else {
                guard format != .json else { throw Unreadable() }
                while at < units.count, units[at] > 32, ![58, 61, 44, 123, 125, 91, 93].contains(units[at]) { at += 1 }
            }
            let name = range(start, at)
            guard !name.isEmpty else { throw Unreadable() }
            try skip()
            guard sign() == 58 || format != .json && sign() == 61 else { throw Unreadable() }
            at += 1
            try skip()
            try readValue(name, in: entry, depth: depth)
        }
    }

    private mutating func readList(_ entry: Int, depth: Int) throws {
        // [B; 1b, 2b] in Minecraft: B, I or L tells what kind of numbers they are.
        if format == .relaxed, [66, 73, 76].contains(sign()), sign(1) == 59 { at += 2 }
        while true {
            try skip(commas: true)
            if isEnd { throw Unreadable() }
            if sign() == 93 { at += 1; return }
            try readValue(Self.noName, in: entry, depth: depth)
        }
    }

    /// Goes behind the quote at the end.
    private mutating func readQuoted() throws {
        let quote = sign(), start = at
        if format == .toml, sign(1) == quote, sign(2) == quote {
            at += 3
            while !(sign() == quote && sign(1) == quote && sign(2) == quote) {
                if isEnd { at = start; throw Unreadable() }
                at += sign() == 92 && quote == 34 ? 2 : 1
            }
            at += 3
            // Up to two more quotes belong to the text.
            while sign() == quote { at += 1 }
            return
        }
        at += 1
        while true {
            let now = sign()
            if isEnd || now == 10 && format != .relaxed { at = start; throw Unreadable() }
            if now == quote { at += 1; return }
            at += now == 92 && !(format == .toml && quote == 39) ? 2 : 1
        }
    }

    private mutating func readBare() {
        while at < units.count, units[at] > 32, ![44, 58, 123, 125, 91, 93, 34, 39].contains(units[at]) || units[at] == 58 && format == .toml, !(units[at] == 35 && format == .toml), !(units[at] == 47 && [42, 47].contains(sign(1))) { at += 1 }
    }

    private func kind(_ bare: ArraySlice<UInt16>) -> TreeText.Kind? {
        let text = String(decoding: bare, as: UTF16.self)
        if ["true", "false", "null"].contains(text) { return .word }
        if Self.isNumber(Array(bare)) { return .number }
        if format == .toml { return bare.first.map { (48...57).contains($0) } == true ? .date : nil }
        return format == .relaxed ? .text : nil
    }

    /// Also hexadecimal, with underscores, and with Minecraft's letter at the end.
    static func isNumber(_ units: [UInt16]) -> Bool {
        // Most texts are ruled out by their first sign.
        guard let first = units.first, units.count < 400, (43...57).contains(first) || first == 73 || first == 78 || first == 105 || first == 110 else { return false }
        if units.allSatisfy({ (48...57).contains($0) }) { return true }
        let text = String(decoding: units, as: UTF16.self)
        return text.wholeMatch(of: /[+-]?((\d[\d_]*\.?[\d_]*|\.\d[\d_]*)([eE][+-]?\d+)?[bBsSlLfFdD]?|0[xX][0-9a-fA-F_]+|0[ob][0-7_]+|Infinity|NaN|inf|nan)/) != nil
    }

    // MARK: Sections and lines

    private mutating func readLines() throws {
        /// The sections by name, so that a second one with the same name goes on with the first.
        var known: [String: Int] = [:], open: [(entry: Int, isList: Bool)] = [], section = 0, sectionPath = ""

        func names(_ start: Int, _ end: Int) -> [Name] {
            guard format == .toml else { return [range(start, end)] }
            // a.b."c.d"
            var result: [Name] = [], from = start, index = start, quote: UInt16 = 0
            func part(_ end: Int) { let (a, b) = trimmed(from, end); if a < b { result.append(range(a, b)) } }
            while index < end {
                let now = units[index]
                if quote != 0 { if now == quote { quote = 0 } } else if now == 34 || now == 39 { quote = now } else if now == 46 { part(index); from = index + 1 }
                index += 1
            }
            part(end)
            return result
        }
        func word(_ name: Name) -> String { String(decoding: units[Int(name.lowerBound)..<Int(name.upperBound)], as: UTF16.self).trimmingCharacters(in: ["\"", "'"]) }
        /// Walks down to a section and makes what is missing.
        func enter(_ path: [Name], from start: Int, _ base: String) -> (Int, String) {
            var entry = start, text = base
            for name in path {
                text += "\u{1}" + word(name)
                if let there = known[text] { entry = there } else { entry = add(.object, name, range(at, at), to: entry); known[text] = entry }
            }
            return (entry, text)
        }

        while !isEnd {
            let line = at
            skipLine()
            var (start, end) = trimmed(line, at)
            let after = at
            // The next line, whatever this one was.
            func goOn() { at = after; if sign() == 13 { at += 1 }; if sign() == 10, at > after || units[after] == 10 { at += 1 } }
            guard start < end else { goOn(); continue }
            let first = units[start]
            if first == 35 || first == 59 && format != .toml || first == 47 && start + 1 < end && units[start + 1] == 47 || first == 33 && format == .lines { goOn(); continue }

            if let now = open.last {
                /// A block reaches from its first line to its last.
                func close() { entries[now.entry].value = entries[now.entry].value.lowerBound..<Int32(end); open.removeLast() }
                if now.isList {
                    if first == 62 { close() } else { add(.text, Self.noName, range(start, end), to: now.entry) }
                    goOn(); continue
                }
                if first == 125 { close(); goOn(); continue }
            }
            if first == 91, open.isEmpty {
                // [section], [a.b] or [[one of many]]
                if format == .toml, let comment = close(start, end) { end = comment }
                let isMany = format == .toml && end - start > 4 && units[start + 1] == 91 && units[end - 1] == 93 && units[end - 2] == 93
                guard units[end - 1] == 93, end - start > 2 else {
                    if format == .toml { at = start; throw Unreadable() }
                    goOn(); continue
                }
                let depth = isMany ? 2 : 1
                let (a, b) = trimmed(start + depth, end - depth)
                var path = names(a, b)
                guard let last = path.last, path.count <= Self.longestName else { at = start; throw Unreadable() }
                if isMany {
                    path.removeLast()
                    let (parent, base) = enter(path, from: 0, "")
                    let text = base + "\u{1}" + word(last)
                    let all = known[text + "\u{2}"] ?? add(.list, last, range(at, at), to: parent)
                    known[text + "\u{2}"] = all
                    section = add(.object, Self.noName, range(at, at), to: all)
                    // What was inside the one before does not count for this one.
                    for key in known.keys where key.hasPrefix(text + "\u{1}") { known[key] = nil }
                    known[text] = section
                    sectionPath = text
                } else { (section, sectionPath) = enter(path, from: 0, "") }
                goOn(); continue
            }

            let parent = open.last?.entry ?? section
            if format == .lines, units[end - 1] == 123 || units[end - 1] == 60, end - start > 1 {
                // name {   or, in Forge's files, S:name <
                var (a, b) = trimmed(start, end - 1)
                while b > a, [58, 61].contains(units[b - 1]) { (a, b) = trimmed(a, b - 1) }
                guard open.count < Self.deepest else { at = start; throw Unreadable() }
                let isList = units[end - 1] == 60
                a = withoutKind(a, b)
                open.append((add(isList ? .list : .object, range(a, b), range(start, end), to: parent), isList))
                goOn(); continue
            }

            guard let (nameEnd, valueStart) = split(start, end) else {
                if format == .toml { at = start; throw Unreadable() }
                add(.data, range(start, end), range(end, end), to: parent)
                goOn(); continue
            }
            let (a, b) = trimmed(format == .lines ? withoutKind(start, nameEnd) : start, nameEnd)
            guard a < b else {
                if format == .toml { at = start; throw Unreadable() }
                goOn(); continue
            }
            if format == .toml {
                var path = names(a, b)
                guard path.count <= Self.longestName, let name = path.popLast() else { at = start; throw Unreadable() }
                let holder = path.isEmpty ? parent : enter(path, from: parent, sectionPath).0
                at = valueStart
                while sign() == 32 || sign() == 9 { at += 1 }
                guard at < end else { throw Unreadable() }
                try readDated(name, in: holder)
                // Only a comment may follow.
                while sign() == 32 || sign() == 9 { at += 1 }
                if sign() == 35 { skipLine() }
                guard isEnd || sign() == 10 || sign() == 13 else { throw Unreadable() }
                while sign() == 13 || sign() == 10 { at += 1 }
                continue
            }
            var (from, to) = trimmed(valueStart, end)
            // A backslash at the end goes on in the next line. Two of them are one that was written.
            goOn()
            while goesOn, !isEnd, units[from..<max(from, to)].reversed().prefix(while: { $0 == 92 }).count % 2 == 1 {
                let next = at
                skipLine()
                to = max(trimmed(next, at).1, next)
                if sign() == 13 { at += 1 }
                if sign() == 10 { at += 1 }
            }
            // The sign at the end of a line, as nginx wants it, is no part of the value.
            if open.last != nil || units[nameEnd] <= 32, to > from, units[to - 1] == 59 { to -= 1 }
            if from > to { from = to }
            let bare = units[from..<to]
            let isWord = ["true", "false"].contains(String(decoding: bare.prefix(6), as: UTF16.self).lowercased())
            add(isWord ? .word : bare.first.map { (43...57).contains($0) } == true && Self.isNumber(Array(bare)) ? .number : .text, range(a, b), range(from, to), to: parent)
        }
        if let last = open.last, last.entry >= 0 { throw Unreadable() }
    }

    /// Dates in TOML may have a space inside. Everything else is as in JSON.
    private mutating func readDated(_ name: Name, in parent: Int) throws {
        let start = at
        if (0...3).allSatisfy({ (48...57).contains(sign($0)) }) && sign(4) == 45 || (48...57).contains(sign(1)) && (48...57).contains(sign()) && sign(2) == 58 {
            while at < units.count, (43...58).contains(units[at]) || [84, 116, 90, 122].contains(units[at]) || units[at] == 32 && at - start == 10 && (48...57).contains(sign(1)) { at += 1 }
            add(.date, name, range(start, at), to: parent)
        } else { try readValue(name, in: parent, depth: 0) }
    }

    private func trimmed(_ start: Int, _ end: Int) -> (Int, Int) {
        var start = start, end = end
        while start < end, units[start] <= 32 || units[start] == 0xFEFF { start += 1 }
        while end > start, units[end - 1] <= 32 { end -= 1 }
        return (start, end)
    }

    /// Where a section title ends, when a comment follows it.
    private func close(_ start: Int, _ end: Int) -> Int? {
        var quote: UInt16 = 0
        for index in start..<end {
            let now = units[index]
            if quote != 0 { if now == quote { quote = 0 } } else if now == 34 || now == 39 { quote = now } else if now == 35 { return trimmed(start, index).1 }
        }
        return nil
    }

    /// Forge writes B:name=true, where the letter tells the kind of value.
    private func withoutKind(_ start: Int, _ end: Int) -> Int { end - start > 2 && units[start + 1] == 58 && [66, 67, 68, 70, 73, 83].contains(units[start]) ? start + 2 : start }

    /// Where the name ends and where the value starts.
    private func split(_ start: Int, _ end: Int) -> (Int, Int)? {
        var quote: UInt16 = 0, colon: Int?, space: Int?
        let from = format == .lines ? withoutKind(start, end) : start
        for index in from..<end {
            let now = units[index]
            if quote != 0 { if now == quote { quote = 0 }; continue }
            if now == 34 || now == 39 && format == .toml { quote = now; continue }
            if now == 92 { continue }
            if now == 61 { return colon.map { ($0, $0 + 1) } ?? (index, index + 1) }
            if format == .toml { continue }
            // "name: a=b" is split at the colon, but only with a space behind it. Otherwise it may be part of the name.
            if now == 58, colon == nil, space == nil || index + 1 < end && units[index + 1] <= 32, index + 1 == end || units[index + 1] <= 32 { colon = index }
            if now <= 32, space == nil { space = index }
        }
        if let colon { return (colon, colon + 1) }
        if format == .toml { return nil }
        if let colon = units[from..<end].firstIndex(of: 58), colon > from, space.map({ colon < $0 }) ?? true { return (colon, colon + 1) }
        return space.map { ($0, $0 + 1) }
    }

    // MARK: Tags

    private struct Tag { let name: String, place: Name, isEnd: Bool, isAlone: Bool, start: Int; var attributes: [(name: Name, value: Name)] = [] }

    /// The next tag. Comments and declarations are passed over.
    private mutating func nextTag() throws -> Tag? {
        while true {
            while at < units.count, units[at] != 60 { at += 1 }
            if isEnd { return nil }
            func starts(_ text: String) -> Bool { units[at...].starts(with: Array(text.utf16)) }
            func jump(_ text: String) throws {
                let goal = Array(text.utf16), start = at
                while at < units.count { if units[at] == goal[0], units[at...].starts(with: goal) { at += goal.count; return }; at += 1 }
                at = start
                throw Unreadable()
            }
            if sign(1) == 63 { try jump("?>"); continue }
            if starts("<!--") { try jump("-->"); continue }
            if starts("<![CDATA[") { try jump("]]>"); continue }
            if sign(1) == 33 {
                // A document type may have a part in brackets.
                while at < units.count, units[at] != 62, units[at] != 91 { at += 1 }
                if sign() == 91 { try jump("]") }
                try jump(">")
                continue
            }
            break
        }
        let start = at, isClosing = sign(1) == 47
        at += isClosing ? 2 : 1
        let name = at
        while at < units.count, units[at] > 32, ![62, 47].contains(units[at]) { at += 1 }
        guard at > name else { at = start; throw Unreadable() }
        let place = range(name, at), text = String(decoding: units[name..<at], as: UTF16.self)
        var attributes: [(Name, Name)] = []
        while true {
            while at < units.count, units[at] <= 32 { at += 1 }
            if isEnd { at = start; throw Unreadable() }
            if sign() == 62 { at += 1; return Tag(name: text, place: place, isEnd: isClosing, isAlone: false, start: start, attributes: attributes) }
            if sign() == 47, sign(1) == 62 { at += 2; return Tag(name: text, place: place, isEnd: false, isAlone: true, start: start, attributes: attributes) }
            let from = at
            while at < units.count, units[at] > 32, ![61, 62, 47].contains(units[at]) { at += 1 }
            let key = range(from, at)
            while at < units.count, units[at] <= 32 { at += 1 }
            guard sign() == 61, !key.isEmpty else { at = from; throw Unreadable() }
            at += 1
            while at < units.count, units[at] <= 32 { at += 1 }
            let quote = sign()
            guard quote == 34 || quote == 39 else { at = from; throw Unreadable() }
            at += 1
            let value = at
            while at < units.count, units[at] != quote { at += 1 }
            if isEnd { at = from; throw Unreadable() }
            attributes.append((key, range(value, at)))
            at += 1
        }
    }

    private mutating func readTags() throws {
        guard let first = try nextTag() else { if format == .plist, units.contains(where: { $0 > 32 }) { throw Unreadable() }; return }
        guard format == .plist else { return try readElement(first, in: 0, depth: 0) }
        guard first.name == "plist", !first.isEnd else { at = first.start; throw Unreadable() }
        guard !first.isAlone, let value = try nextTag(), !value.isEnd else { return }
        switch value.name {
        case "dict", "array":
            entries[0].kind = value.name == "dict" ? .object : .list
            if !value.isAlone { try readList(value.name, 0, depth: 0) }
            entries[0].value = range(value.start, at)
        default: try readListed(value, Self.noName, in: 0, depth: 0)
        }
    }

    /// The text up to the end of a tag that holds nothing else.
    private mutating func readContent(_ tag: Tag) throws -> Name {
        if tag.isAlone { return range(at, at) }
        let start = at
        guard let end = try nextTag(), end.isEnd, end.name == tag.name else { throw Unreadable() }
        return range(start, end.start)
    }

    private mutating func readList(_ name: String, _ entry: Int, depth: Int) throws {
        var key: Name?
        while let tag = try nextTag() {
            if tag.isEnd { guard tag.name == name, key == nil else { at = tag.start; throw Unreadable() }; return }
            if name == "dict", key == nil {
                guard tag.name == "key" else { at = tag.start; throw Unreadable() }
                key = try readContent(tag)
                continue
            }
            try readListed(tag, key ?? Self.noName, in: entry, depth: depth + 1)
            key = nil
        }
        throw Unreadable()
    }

    private mutating func readListed(_ tag: Tag, _ name: Name, in parent: Int, depth: Int) throws {
        guard depth < Self.deepest else { throw Unreadable() }
        switch tag.name {
        case "dict", "array":
            let new = add(tag.name == "dict" ? .object : .list, name, range(tag.start, at), to: parent)
            if !tag.isAlone { try readList(tag.name, new, depth: depth) }
            entries[new].value = range(tag.start, at)
        case "true", "false":
            guard tag.isAlone else { at = tag.start; throw Unreadable() }
            add(.word, name, range(tag.start, at), to: parent)
        case "string": add(tag.isAlone ? .data : .text, name, try readContent(tag), to: parent)
        case "integer", "real": add(.number, name, try readContent(tag), to: parent)
        case "date": add(.date, name, try readContent(tag), to: parent)
        case "data": add(.data, name, try readContent(tag), to: parent)
        default: at = tag.start; throw Unreadable()
        }
    }

    /// Any XML: attributes come first, then what is inside.
    private mutating func readElement(_ tag: Tag, in parent: Int, depth: Int) throws {
        guard depth < Self.deepest, !tag.isEnd else { at = tag.start; throw Unreadable() }
        let inside = at
        if tag.isAlone, tag.attributes.isEmpty { add(.data, tag.place, range(at, at), to: parent); return }
        var new = -1
        func hold() { if new < 0 { new = add(.object, tag.place, range(tag.start, inside), to: parent); for (name, value) in tag.attributes { add(.text, name, value, to: new) } } }
        if !tag.attributes.isEmpty { hold() }
        if tag.isAlone { return }
        var textStart = at
        while let next = try nextTag() {
            let (a, b) = trimmed(textStart, next.start)
            if next.isEnd {
                guard next.name == tag.name else { at = next.start; throw Unreadable() }
                // Comments around it are not part of the text.
                let isPlain = !units[a..<b].contains(60) || units[a..<b].starts(with: Array("<![CDATA[".utf16))
                if new < 0 { add(isPlain && a < b ? .text : .data, tag.place, isPlain ? range(a, b) : range(a, a), to: parent) } else if a < b, isPlain { add(.text, Self.noName, range(a, b), to: new) }
                return
            }
            hold()
            try readElement(next, in: new, depth: depth + 1)
            textStart = at
        }
        throw Unreadable()
    }
}
