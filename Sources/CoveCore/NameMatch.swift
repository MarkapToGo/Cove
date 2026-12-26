import Foundation

/// Finds names from what someone types. Upper case and accents do not matter.
public enum NameMatch {
    private static func fold(_ text: String) -> String {
        // Most names are plain, and those don't need the slow way.
        if text.utf8.allSatisfy({ $0 < 128 }) { return text.lowercased() }
        return text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }

    /// For filtering: every typed word has to appear somewhere in the name.
    public static func filter(_ query: String) -> @Sendable (String) -> Bool {
        let words = fold(query).split(separator: " ").map(String.init)
        return { name in
            let name = fold(name)
            return words.allSatisfy(name.contains)
        }
    }

    static func isSame(_ a: String, _ b: String) -> Bool { fold(a).trimmingCharacters(in: .whitespaces) == fold(b).trimmingCharacters(in: .whitespaces) }

    /// Also finds items by a tag, when its whole name was typed. Other words never look at tags, which keeps them fast.
    public static func filter(_ query: String, tags: [String]) -> @Sendable (_ name: String, _ url: URL) -> Bool {
        let matches = filter(query)
        guard tags.contains(where: { isSame($0, query) }) else { return { name, _ in matches(name) } }
        return { name, url in matches(name) || Tag.of(url).contains { isSame($0.name, query) } }
    }

    /// For jumping: how well a name fits, or nil if it does not. Letters may be left out ("dwn" finds "Downloads").
    public static func score(_ query: String, _ name: String) -> Int? {
        let query = fold(query).trimmingCharacters(in: .whitespaces), name = fold(name)
        guard !query.isEmpty else { return 0 }
        if name == query { return 1000 }
        let brevity = max(0, 50 - name.count)
        if name.hasPrefix(query) { return 800 + brevity }
        let words = name.split { !$0.isLetter && !$0.isNumber }
        if words.contains(where: { $0.hasPrefix(query) }) { return 600 + brevity }
        if name.contains(query) { return 400 + brevity }
        let parts = query.split(separator: " ")
        if parts.count > 1, parts.allSatisfy({ name.contains($0) }) { return 300 + brevity }
        // Letters left out within one word ("dwn"), or the first letters of the words ("zb" for "Zwei Bereiche").
        let wanted = query.filter { $0 != " " }
        guard wanted.count > 1 else { return nil }
        if String(words.compactMap(\.first)).hasPrefix(wanted) { return 250 + brevity }
        for word in words where word.first == wanted.first {
            var rest = wanted[...]
            for letter in word where letter == rest.first { rest.removeFirst() }
            if rest.isEmpty { return 100 + brevity }
        }
        return nil
    }
}
