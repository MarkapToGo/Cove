import Foundation

/// Adding, renaming and deleting entries, and the comments that explain them.
/// Every change is tried first. If the text would no longer make the same sense afterwards, there is none.
extension TreeText {
    public enum New: Sendable, CaseIterable { case text, number, word, object, list }
    public struct Added: Sendable {
        public let change: TableText.Change
        /// The places from the root down to the new entry.
        public let path: [Int]
    }

    // MARK: Places in the text

    private func isSpace(_ unit: UInt16) -> Bool { unit == 32 || unit == 9 }
    private func isEnd(_ unit: UInt16) -> Bool { unit == 10 || unit == 13 }
    private func lineStart(_ place: Int) -> Int { var at = min(place, units.count); while at > 0, !isEnd(units[at - 1]) { at -= 1 }; return at }
    private func lineEnd(_ place: Int) -> Int { var at = place; while at < units.count, !isEnd(units[at]) { at += 1 }; return at }
    private func nextLine(_ place: Int) -> Int {
        var at = lineEnd(place)
        if at < units.count, units[at] == 13 { at += 1 }
        if at < units.count, units[at] == 10 { at += 1 }
        return at
    }
    private func string(_ start: Int, _ end: Int) -> String { start < end ? String(decoding: units[start..<end], as: UTF16.self) : "" }
    private func isFirst(_ place: Int) -> Bool { var at = place; while at > 0, isSpace(units[at - 1]) { at -= 1 }; return at == 0 || isEnd(units[at - 1]) }
    private func indent(_ place: Int) -> String {
        let start = lineStart(place)
        var at = start
        while at < units.count, isSpace(units[at]) { at += 1 }
        return string(start, at)
    }

    private var hasLines: Bool { format == .lines || format == .toml }

    /// Entries between brackets, separated by commas.
    private func isInline(_ holder: Int) -> Bool {
        switch format {
        case .json, .relaxed: return true
        case .toml:
            let value = entries[holder].value
            return !value.isEmpty && [91, 123].contains(units[Int(value.lowerBound)])
        default: return false
        }
    }

    /// An entry with a line of its own, not a section.
    private func isLine(_ entry: Int) -> Bool { !holds(entry) || !entries[entry].value.isEmpty }

    /// Where an entry starts, with its name.
    private func start(_ entry: Int, inline: Bool) -> Int {
        let this = entries[entry]
        var at = Int(this.name.lowerBound >= 0 ? this.name.lowerBound : this.value.lowerBound)
        if hasLines, !inline {
            at = lineStart(at)
            while at < units.count, isSpace(units[at]) { at += 1 }
        } else if format == .plist, this.name.lowerBound >= 0 || ![.object, .list, .word].contains(this.kind) {
            while at > 0, units[at - 1] != 60 { at -= 1 }
            at = max(0, at - 1)
        }
        return at
    }

    /// Behind the last sign of an entry.
    private func end(_ entry: Int) -> Int {
        let this = entries[entry], at = Int(this.value.upperBound)
        guard format == .plist, ![.object, .list, .word].contains(this.kind) else { return at }
        if this.value.isEmpty, at > 1, units[at - 1] == 62, units[at - 2] == 47 { return at }
        return (units[at...].firstIndex(of: 62) ?? units.count - 1) + 1
    }

    /// Behind spaces and comments.
    private func skipped(_ place: Int) -> Int {
        var at = place
        while at < units.count {
            if units[at] <= 32 { at += 1 }
            else if isComment(at), units[at] != 47 || units[at + 1] == 47 { at = lineEnd(at) }
            else if isComment(at) { at += 2; while at < units.count, !(units[at] == 47 && units[at - 1] == 42) { at += 1 }; at = min(units.count, at + 1) }
            else { break }
        }
        return at
    }

    private func parents() -> [Int] {
        var result = [Int](repeating: -1, count: entries.count)
        for entry in entries.indices {
            var next = entries[entry].first
            while next >= 0 { result[Int(next)] = entry; next = entries[Int(next)].next }
        }
        return result
    }

    // MARK: Comments

    private func isComment(_ at: Int) -> Bool {
        guard at < units.count else { return false }
        let now = units[at], next = at + 1 < units.count ? units[at + 1] : 0
        switch format {
        case .json, .relaxed: return now == 35 || now == 47 && (next == 47 || next == 42)
        case .toml: return now == 35
        case .lines: return now == 35 || now == 59 || now == 33 || now == 47 && next == 47
        case .plist, .xml: return now == 60 && next == 33 && at + 3 < units.count && units[at + 2] == 45 && units[at + 3] == 45
        }
    }

    /// Where the comment lines right above a line begin.
    private func above(_ line: Int) -> Int {
        var top = line
        while top > 0 {
            var from = lineStart(top - 1 - (top > 1 && units[top - 1] == 10 && units[top - 2] == 13 ? 1 : 0)), at = from
            let text = string(from, lineEnd(from)).trimmingCharacters(in: .whitespaces)
            if let sign = ["*/": "/*", "-->": "<!--"].first(where: { !hasLines && text.hasSuffix($0.key) })?.value {
                // It may have begun some lines before.
                var tries = 0
                while !string(from, lineEnd(from)).contains(sign), from > 0, tries < 200 { from = lineStart(from - 1); tries += 1 }
                at = from
            }
            while at < units.count, isSpace(units[at]) { at += 1 }
            guard isComment(at) else { break }
            top = from
        }
        return top
    }

    /// What a comment right above an entry or behind it says.
    public func note(_ entry: Int) -> String? {
        guard entry != Self.root else { return nil }
        let first = Int(entries[entry].name.lowerBound >= 0 ? entries[entry].name.lowerBound : entries[entry].value.lowerBound)
        let begin = format == .plist || format == .xml ? units[..<first].lastIndex(of: 60) ?? first : first
        var lines: [Substring] = [], text = ""
        // A section and everything it is named after stand in one line. The comment belongs to the last.
        let isOwn = hasLines ? !holds(entry) || !entries[entry].value.isEmpty || !entries[entry].name.isEmpty : isFirst(begin)
        if isOwn, !hasLines || lineStart(begin) == begin || isFirst(begin) || isFirstName(begin) {
            let line = lineStart(begin), top = above(line)
            if top < line { text = string(top, line) }
        }
        if format != .lines, format != .plist, format != .xml, !holds(entry) || !entries[entry].value.isEmpty {
            var at = end(entry)
            while at < units.count, isSpace(units[at]) || units[at] == 44 { at += 1 }
            if isComment(at) { text += string(at, lineEnd(at)) }
        }
        guard !text.isEmpty else { return nil }
        lines = text.split(whereSeparator: \.isNewline)
        let clean = lines.map { line in
            var line = line.trimmingCharacters(in: .whitespaces)
            for end in ["*/", "-->"] where line.hasSuffix(end) { line.removeLast(end.count) }
            if line.hasPrefix("<!--") { line.removeFirst(4) }
            return line.trimmingCharacters(in: CharacterSet(charactersIn: "/*#;! \t"))
        }.filter { $0.contains { $0.isLetter || $0.isNumber } }
        return clean.isEmpty ? nil : clean.joined(separator: "\n")
    }

    /// Whether only brackets, a letter for the kind or other names stand before a name in its line.
    private func isFirstName(_ place: Int) -> Bool {
        let before = string(lineStart(place), place).trimmingCharacters(in: .whitespaces)
        return before.allSatisfy { $0 == "[" || $0 == "\"" } || format == .lines && before.count == 2 && before.last == ":"
            || format == .toml && before.hasPrefix("[") && !string(place, lineEnd(place)).prefix { $0 != "]" }.contains(".")
    }

    public func hasNotes() -> Bool {
        switch format {
        case .toml: guard units.contains(35) else { return false }
        case .json, .relaxed: guard units.contains(47) || units.contains(35) else { return false }
        default: break
        }
        return entries.indices.contains { note($0) != nil }
    }

    /// What is inside, in a few words.
    public func preview(_ entry: Int, longest: Int = 90) -> String {
        guard holds(entry) else { return value(entry, longest: longest) }
        var parts: [String] = [], length = 0, next = entries[entry].first
        while next >= 0, length < longest {
            let child = Int(next)
            var text: String
            if !holds(child) { text = value(child, longest: 40) }
            else {
                // Many things tell what they are by one of these.
                let inside = children(of: child).prefix(30), told = ["name", "title", "id", "type", "item", "key"].lazy.compactMap { wanted in inside.first { !holds($0) && name($0)?.lowercased() == wanted } }.first
                text = name(child) == nil ? told.map { value($0, longest: 40) } ?? "…" : "…"
            }
            if let name = name(child) { text = text == "…" ? name : "\(name): \(text)" }
            text = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            parts.append(text)
            length += text.count + 2
            next = entries[child].next
        }
        return parts.joined(separator: ", ") + (next >= 0 ? ", …" : "")
    }

    /// Where a line really ends, behind the ";" that some programs want there.
    private func endOfLine(_ entry: Int) -> Int? {
        let end = end(entry)
        guard format == .lines, end < units.count, units[end] == 59 else { return nil }
        let rest = string(end + 1, lineEnd(end))
        return rest.allSatisfy(\.isWhitespace) ? end + 1 : nil
    }

    // MARK: Trying a change

    private func after(_ range: Range<Int>, _ text: String) -> (TableText.Change, TreeText) {
        var new = units
        new.replaceSubrange(range, with: Array(text.utf16))
        return (TableText.Change(range: NSRange(location: range.lowerBound, length: range.count), text: text), TreeText(String(decoding: new, as: UTF16.self), ending: ending))
    }

    public var canRearrange: Bool { format != .xml && badLine == nil }

    // MARK: Deleting

    /// Takes an entry away with everything in it, its comma and the comments right above it.
    public func deleting(_ entry: Int) -> TableText.Change? {
        guard canRearrange, entries.indices.contains(entry), entry != Self.root else { return nil }
        let parents = parents(), parent = parents[entry], inline = isInline(parent)
        var inside: Set<Int> = [], open = [entry]
        while let next = open.popLast() { inside.insert(next); open += children(of: next) }
        var range: Range<Int>, text = ""

        /// Whole lines, if nothing else stands in them.
        func whole(_ from: Int, _ to: Int) -> Range<Int> {
            var rest = to
            while rest < units.count, isSpace(units[rest]) { rest += 1 }
            let isLast = rest >= units.count || isEnd(units[rest])
            let hasNote = !isLast && format != .plist && isComment(rest) && (units[rest] == 35 || units[rest + 1] == 47)
            if isFirst(from), isLast || hasNote { return above(lineStart(from))..<nextLine(rest) }
            return from..<rest
        }

        if hasLines, !inline, !isLine(entry) {
            // A section: up to the next line that belongs to something else.
            let from = inside.map { start($0, inline: false) }.min() ?? 0, line = lineStart(from)
            var next = units.count
            for other in entries.indices.dropFirst() where !inside.contains(other) {
                let at = lineStart(start(other, inline: false))
                if at > line { next = min(next, above(at)) }
            }
            guard inside.allSatisfy({ start($0, inline: false) < next || isInline(parents[$0]) }) else { return nil }
            range = above(line)..<next
        } else {
            let from = start(entry, inline: inline), to = endOfLine(entry) ?? end(entry), comma = inline ? skipped(to) : 0
            range = whole(from, to)
            if inline, comma < units.count, units[comma] == 44 { range = whole(from, comma + 1) }
            else if inline, let before = children(of: parent).last(where: { $0 < entry }) {
                // The last one: the comma before it has to go too.
                let comma = skipped(end(before))
                if comma < from, units[comma] == 44, range.lowerBound == from, !isFirst(from) {
                    text = string(comma + 1, from).trimmingCharacters(in: .whitespaces)
                    range = comma..<to
                } else if comma < from, units[comma] == 44 {
                    text = string(comma + 1, max(comma + 1, range.lowerBound))
                    range = comma..<range.upperBound
                }
            }
        }
        let (change, new) = after(range, text)
        // Sections named only on the way to this one go with it.
        let least = entries.count - inside.count - 20
        guard new.badLine == nil, new.count <= entries.count - inside.count, new.count >= (hasLines ? least : entries.count - inside.count) else { return nil }
        return change
    }

    // MARK: Renaming

    public func renaming(_ entry: Int, to name: String) -> TableText.Change? {
        guard canRearrange, entries.indices.contains(entry), let old = self.name(entry), old != name else { return nil }
        let place = entries[entry].name, parent = parents()[entry]
        guard !children(of: parent).contains(where: { self.name($0) == name }), let written = writtenName(name, like: string(Int(place.lowerBound), Int(place.upperBound))) else { return nil }
        let (change, new) = after(Int(place.lowerBound)..<Int(place.upperBound), written)
        guard new.badLine == nil, new.count == count, zip(entries, new.entries).allSatisfy({ $0.kind == $1.kind && $0.first == $1.first && $0.next == $1.next }), new.name(entry) == name else { return nil }
        return change
    }

    private func writtenName(_ name: String, like old: String?) -> String? {
        guard !name.isEmpty, !name.contains(where: \.isNewline) else { return nil }
        func quoted(_ quote: String) -> String { quote + name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: quote, with: "\\" + quote).replacingOccurrences(of: "\t", with: "\\t") + quote }
        let quote = old.flatMap(Self.quote).map(String.init)
        switch format {
        case .plist, .xml: return name.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        case .lines: return name.trimmingCharacters(in: .whitespaces) == name ? quote.map { $0 + name + $0 } ?? name : nil
        case .json: return quoted("\"")
        case .relaxed:
            if let quote { return quoted(quote) }
            return name.wholeMatch(of: /[A-Za-z_$][A-Za-z0-9_$]*/) != nil ? name : quoted("\"")
        case .toml: return name.wholeMatch(of: /[A-Za-z0-9_\-]+/) != nil && quote == nil ? name : quoted("\"")
        }
    }

    // MARK: Adding

    /// What can be added there.
    public func kinds(for holder: Int) -> [New] {
        guard canRearrange, holds(holder) else { return [] }
        if format == .toml, !isInline(holder), kind(holder) == .list { return [] }
        guard format == .lines else { return New.allCases }
        if kind(holder) == .list { return [.text] }
        return holder == Self.root ? [.text, .number, .word, .object] : [.text, .number, .word]
    }

    /// A new entry behind another one, or as the last. Its name gets a number if it is taken.
    public func adding(_ new: New, named wish: String, to holder: Int, after sibling: Int? = nil) -> Added? {
        guard kinds(for: holder).contains(new) else { return nil }
        let all = children(of: holder), isList = kind(holder) == .list, taken = Set(all.compactMap(name))
        var name = wish, number = 2
        while taken.contains(name) { name = wish + String(number); number += 1 }
        let isSection = new == .object && hasLines && holder == Self.root
        let inline = isInline(holder), last = sibling ?? all.last

        /// Name and value, written like the entry before.
        func written(_ like: Int?) -> String? {
            let raw: String
            switch (format, new) {
            case (.plist, .text): raw = "<string></string>"
            case (.plist, .number): raw = "<integer>0</integer>"
            case (.plist, .word): raw = "<false/>"
            case (.plist, .object): raw = "<dict/>"
            case (.plist, .list): raw = "<array/>"
            case (.lines, .text): raw = isList ? name : ""
            case (_, .text): raw = "\"\""
            case (_, .number): raw = "0"
            case (_, .word): raw = "false"
            case (_, .object): raw = "{}"
            case (_, .list): raw = "[]"
            }
            guard !isList else { return raw }
            let before = like.map { entries[$0] }.flatMap { $0.name.lowerBound >= 0 ? $0 : nil }
            guard let key = writtenName(name, like: before.map { string(Int($0.name.lowerBound), Int($0.name.upperBound)) }) else { return nil }
            if format == .plist { return "<key>\(key)</key>\u{1}\(raw)" }
            var sign = format == .toml ? " = " : format == .lines ? "=" : ": "
            if let before, let like, !(format == .lines && holds(like)), before.value.lowerBound >= before.name.upperBound {
                let found = string(Int(before.name.upperBound), Int(before.value.lowerBound))
                if found.count < 12, !found.contains(where: \.isNewline), found.contains(where: { $0 == "=" || $0 == ":" }), found.allSatisfy({ $0 == "=" || $0 == ":" || $0 == " " || $0 == "\t" }) { sign = found }
            }
            // Forge tells the kind with a letter before the name.
            var letter = "", closing = ""
            if format == .lines, let before, let like, endOfLine(like) != nil {
                closing = ";"
                if before.value.lowerBound > before.name.upperBound, string(Int(before.name.upperBound), Int(before.value.lowerBound)).allSatisfy(\.isWhitespace) { sign = " " }
            }
            if format == .lines, let before, let like, start(like, inline: false) + 2 == Int(before.name.lowerBound) { letter = new == .text ? "S:" : new == .number ? "I:" : "B:" }
            return letter + key + sign + raw + closing
        }
        func put(_ text: String, _ lead: String) -> String { text.replacingOccurrences(of: "\u{1}", with: lead) }

        var range: Range<Int>, text: String
        if isSection {
            guard let key = writtenName(name, like: nil) else { return nil }
            let isEmpty = !units.contains { $0 > 32 }
            range = units.count..<units.count
            text = (isEmpty ? "" : units.last.map(isEnd) == true ? "\n" : "\n\n") + "[\(key)]\n"
        } else if hasLines, !inline {
            // Behind the last line of this section, before the sections in it.
            let before = [sibling].compactMap { $0 }.first(where: isLine) ?? all.last(where: isLine)
            // Behind a block, or in one without lines, it is written like the lines of the rest of the file.
            let model = before.map(holds) ?? true ? entries.indices.dropFirst().first { !holds($0) && endOfLine($0) != nil } ?? before : before
            guard let line = written(model) else { return nil }
            if let before {
                let at = lineEnd(end(before))
                (range, text) = (at..<at, "\n" + indent(start(before, inline: false)) + line)
            } else if holder != Self.root {
                let place = entries[holder], at = lineEnd(Int(place.name.lowerBound >= 0 ? place.name.lowerBound : place.value.lowerBound))
                (range, text) = (at..<at, "\n" + (format == .lines && !place.value.isEmpty ? indent(at) + step : "") + line)
            } else if let first = all.first {
                let at = above(lineStart(start(first, inline: false)))
                (range, text) = (at..<at, line + "\n\n")
            } else { (range, text) = (units.count..<units.count, (units.isEmpty || isEnd(units[units.count - 1]) ? "" : "\n") + line + "\n") }
        } else if let last {
            let at = end(last), from = start(last, inline: inline), isOwn = isFirst(from), lead = isOwn ? "\n" + indent(from) : format == .plist ? "" : " "
            guard let entry = written(last) else { return nil }
            range = at..<at
            if !inline { text = lead + put(entry, lead) } else {
                let comma = skipped(at), hasComma = comma < units.count && units[comma] == 44
                // In relaxed files a new line can be enough.
                var needsComma = true
                if format == .relaxed, isOwn, !hasComma, all.count > 1 {
                    if last != all.last { needsComma = false } else if let before = all.dropLast().last { let place = skipped(end(before)); needsComma = place < units.count && units[place] == 44 }
                }
                if holder == Self.root, ["jsonl", "ndjson"].contains(ending) { needsComma = false }
                var tail = at
                while tail < units.count, isSpace(units[tail]) || units[tail] == 44 { tail += 1 }
                if isOwn, isComment(tail), units[tail] == 35 || units[tail + 1] == 47 {
                    // The comment behind an entry stays with it.
                    let end = lineEnd(tail)
                    range = at..<end
                    text = (needsComma && !hasComma ? "," : "") + string(at, end) + lead + entry + (hasComma ? "," : "")
                } else { text = (needsComma ? "," : "") + lead + entry }
            }
        } else {
            guard let entry = written(nil) else { return nil }
            let place = entries[holder].value
            if place.isEmpty {
                guard holder == Self.root, !units.contains(where: { $0 > 32 }), format != .plist else { return nil }
                (range, text) = (0..<units.count, "{\n  \(entry)\n}\n")
            } else {
                let from = Int(place.lowerBound), to = Int(place.upperBound), base = indent(from), isShort = format == .toml || !units.contains(10), lead = "\n" + base + step
                if format == .plist {
                    let name = kind(holder) == .list ? "array" : "dict"
                    (range, text) = (from..<to, "<\(name)>" + lead + put(entry, lead) + "\n\(base)</\(name)>")
                } else if units[from + 1..<to - 1].allSatisfy({ $0 <= 32 }) {
                    (range, text) = (from + 1..<to - 1, isShort ? isList ? entry : " \(entry) " : lead + entry + "\n" + base)
                } else { (range, text) = (from + 1..<from + 1, lead + entry) }
            }
        }

        let (change, made) = after(range, text)
        guard made.badLine == nil, made.count == count + 1 else { return nil }
        // Down the same way as before, to where it has to be now.
        let parents = parents()
        var path: [Int] = [], now = holder
        while now != Self.root { guard let place = children(of: parents[now]).firstIndex(of: now) else { return nil }; path.insert(place, at: 0); now = parents[now] }
        var there = Self.root
        for place in path { let inside = made.children(of: there); guard inside.indices.contains(place) else { return nil }; there = inside[place] }
        let inside = made.children(of: there), place = isList ? sibling.flatMap { all.firstIndex(of: $0) }.map { $0 + 1 } ?? inside.count - 1 : inside.firstIndex { made.name($0) == name }
        guard inside.count == all.count + 1, let place else { return nil }
        return Added(change: change, path: path + [place])
    }

    /// How far each level is moved to the right in this file.
    private var step: String {
        var at = 0, least = 0, lines = 0
        while at < units.count, lines < 300 {
            if units[at] == 9 { return "\t" }
            var spaces = 0
            while at < units.count, units[at] == 32 { spaces += 1; at += 1 }
            if spaces > 0, at < units.count, !isEnd(units[at]) { least = least == 0 ? spaces : min(least, spaces) }
            at = nextLine(at)
            lines += 1
        }
        return least > 0 ? String(repeating: " ", count: min(least, 8)) : format == .plist ? "\t" : "  "
    }
}
