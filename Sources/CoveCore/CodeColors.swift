import Foundation

/// Finds the parts of a program text that get a color. Simple and fast rather than perfect: it knows words, not grammar.
public struct CodeLanguage: Sendable {
    public enum Part: Sendable { case comment, string, number, keyword, type, key }
    public struct Token: Sendable, Equatable {
        public let range: NSRange, part: Part
        public init(_ range: NSRange, _ part: Part) { self.range = range; self.part = part }
    }

    private enum Style: Sendable { case code, tags, markdown }
    private struct Quote: Sendable {
        let mark: [UInt16], spansLines: Bool, escapes: Bool
        init(_ mark: String, spansLines: Bool = false, escapes: Bool = true) { self.mark = Array(mark.utf16); self.spansLines = spansLines; self.escapes = escapes }
    }

    private var style = Style.code
    private var line: [[UInt16]] = [], block: ([UInt16], [UInt16])?
    private var quotes = [Quote("\""), Quote("'")]
    private var keywords: Set<String> = []
    /// Words that start with a capital letter are types.
    private var hasTypes = false
    private var ignoresCase = false
    /// The sign after a name that makes it a key, as in "name: value".
    private var keySign: UInt16?
    private var keysAreQuoted = false

    // MARK: Which language

    public static func of(_ url: URL, firstLine: Substring = "") -> CodeLanguage? {
        if let known = named(url.pathExtension) { return known }
        switch url.lastPathComponent.lowercased() {
        case "makefile", "dockerfile", "gemfile", ".gitignore", ".zshrc", ".bashrc", ".zprofile", ".bash_profile", ".env": return named("sh")
        default: break
        }
        guard firstLine.hasPrefix("#!") else { return nil }
        return named(firstLine.contains("python") ? "py" : firstLine.contains("node") ? "js" : firstLine.contains("ruby") ? "rb" : "sh")
    }

    /// By file ending, or by the name written above a code block.
    public static func named(_ name: String) -> CodeLanguage? {
        let c = "auto break case char const continue default do double else enum extern float for goto if inline int long register return short signed sizeof static struct switch typedef union unsigned void volatile while bool true false NULL"
        switch name.lowercased() {
        case "swift":
            var it = make("actor any as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough false fileprivate final for func get guard if import in indirect infix init inout internal is isolated lazy let mutating nil nonisolated nonmutating open operator optional override package postfix precedencegroup prefix private protocol public repeat required rethrows return self Self set some static struct subscript super switch throw throws true try typealias unowned var weak where while willSet didSet")
            it.quotes = [Quote("\"\"\"", spansLines: true), Quote("\"")]
            return it
        case "c", "h": return make(c)
        case "cpp", "cc", "cxx", "hpp", "hh", "c++": return make(c + " alignas alignof catch class concept constexpr consteval co_await co_return co_yield decltype delete explicit export final friend mutable namespace new noexcept nullptr operator override private protected public requires static_assert template this throw try typeid typename using virtual")
        case "m", "mm", "objective-c": return make(c + " id self super nil YES NO instancetype nonatomic strong weak copy assign readonly readwrite")
        case "java": return make("abstract assert boolean break byte case catch char class const continue default do double else enum extends final finally float for if implements import instanceof int interface long native new null package private protected public record return sealed short static strictfp super switch synchronized this throw throws transient true false try var void volatile while yield")
        case "kt", "kts", "kotlin": return make("abstract as break by catch class companion const constructor continue data do else enum false final finally for fun if import in init inline interface internal is it lateinit null object open operator out override package private protected public return sealed super suspend this throw true try typealias val var vararg when where while")
        case "cs", "csharp": return make("abstract as async await base bool break byte case catch char class const continue decimal default delegate do double else enum event explicit extern false finally fixed float for foreach if implicit in int interface internal is lock long namespace new null object operator out override params private protected public readonly record ref return sbyte sealed short static string struct switch this throw true try typeof uint ulong using var virtual void volatile while yield")
        case "js", "mjs", "cjs", "jsx", "javascript", "ts", "tsx", "typescript":
            var it = make("abstract any as async await boolean break case catch class const continue debugger declare default delete do else enum export extends false finally for from function get if implements import in infer instanceof interface is keyof let namespace never new null number object of private protected public readonly return satisfies set static string super switch symbol this throw true try type typeof undefined unknown var void while with yield")
            it.quotes.append(Quote("`", spansLines: true))
            return it
        case "go":
            var it = make("break case chan const continue default defer else fallthrough false for func go goto if import interface iota map nil package range return select struct switch true type var bool byte error float32 float64 int int8 int16 int32 int64 rune string uint uint8 uint16 uint32 uint64 uintptr any")
            it.quotes.append(Quote("`", spansLines: true, escapes: false))
            return it
        case "rs", "rust":
            var it = make("as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while bool char f32 f64 i8 i16 i32 i64 i128 isize str u8 u16 u32 u64 u128 usize")
            // A single quote also marks lifetimes.
            it.quotes = [Quote("\"", spansLines: true)]
            return it
        case "php":
            var it = make("abstract and array as break callable case catch class clone const continue declare default do echo else elseif empty enum extends false final finally fn for foreach function global goto if implements include include_once instanceof insteadof interface isset list match namespace new null or print private protected public readonly require require_once return static switch throw trait true try unset use var while xor yield")
            it.line.append(Array("#".utf16))
            return it
        case "py", "python":
            var it = make("and as assert async await break case class continue def del elif else except False finally for from global if import in is lambda match None nonlocal not or pass raise return self True try while with yield", line: ["#"], block: nil)
            it.quotes = [Quote("\"\"\"", spansLines: true), Quote("'''", spansLines: true), Quote("\""), Quote("'")]
            return it
        case "rb", "ruby": return make("alias and begin break case class def defined? do else elsif end ensure false for if in module next nil not or redo rescue retry return self super then true undef unless until when while yield require attr_accessor attr_reader", line: ["#"], block: nil)
        case "sh", "zsh", "bash", "shell", "console", "command", "fish":
            var it = make("if then else elif fi for while until do done case esac in function return exit export local readonly declare set unset shift source alias echo cd eval exec trap", line: ["#"], block: nil)
            it.hasTypes = false
            it.quotes = [Quote("\"", spansLines: true), Quote("'", spansLines: true, escapes: false)]
            return it
        case "sql":
            var it = make("select from where insert into values update set delete create table view index drop alter add column primary key foreign references not null unique default and or in is like between join left right inner outer full on as order by group having limit offset union all distinct case when then else end begin commit rollback exists integer text varchar boolean date timestamp", line: ["--"])
            it.ignoresCase = true
            it.hasTypes = false
            return it
        case "css", "scss", "less":
            var it = make("important media import keyframes supports from to")
            it.line = name.lowercased() == "css" ? [] : it.line
            (it.keySign, it.hasTypes) = (58, false)
            return it
        case "json", "jsonc", "json5":
            var it = make("true false null")
            (it.keySign, it.keysAreQuoted, it.hasTypes) = (58, true, false)
            return it
        case "yaml", "yml":
            var it = make("true false null yes no on off", line: ["#"], block: nil)
            (it.keySign, it.keysAreQuoted, it.hasTypes) = (58, true, false)
            return it
        case "toml", "ini", "conf", "cfg", "properties", "env":
            var it = make("true false", line: ["#", ";"], block: nil)
            (it.keySign, it.hasTypes) = (61, false)
            return it
        case "html", "htm", "xhtml", "xml", "svg", "plist", "vue":
            var it = CodeLanguage()
            it.style = .tags
            return it
        case "md", "markdown", "mdown", "mkd":
            var it = CodeLanguage()
            it.style = .markdown
            return it
        default: return nil
        }
    }

    private static func make(_ words: String, line: [String] = ["//"], block: (String, String)? = ("/*", "*/")) -> CodeLanguage {
        var it = CodeLanguage()
        it.keywords = Set(words.split(separator: " ").map(String.init))
        it.line = line.map { Array($0.utf16) }
        it.block = block.map { (Array($0.0.utf16), Array($0.1.utf16)) }
        it.hasTypes = true
        return it
    }

    // MARK: Finding the parts

    public func tokens(in text: String) -> [Token] {
        let s = Array(text.utf16)
        switch style {
        case .code: return code(s)
        case .tags: return tags(s)
        case .markdown: return markdown(s)
        }
    }

    private static let newline: UInt16 = 10, backslash: UInt16 = 92
    private static func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
    private static func isLetter(_ c: UInt16) -> Bool { c >= 65 && c <= 90 || c >= 97 && c <= 122 || c == 95 || c == 36 || c >= 128 }
    private static func isSpace(_ c: UInt16) -> Bool { c == 32 || c == 9 }

    private static func matches(_ s: [UInt16], _ at: Int, _ what: [UInt16]) -> Bool {
        guard at + what.count <= s.count else { return false }
        for index in what.indices where s[at + index] != what[index] { return false }
        return true
    }

    private static func end(_ s: [UInt16], from: Int, of what: [UInt16]) -> Int {
        var at = from
        while at < s.count { if matches(s, at, what) { return at + what.count }; at += 1 }
        return s.count
    }

    private static func lineEnd(_ s: [UInt16], _ from: Int) -> Int { s[from...].firstIndex(of: newline) ?? s.count }

    private func code(_ s: [UInt16]) -> [Token] {
        var tokens: [Token] = [], i = 0
        func add(_ from: Int, _ to: Int, _ part: Part) { tokens.append(Token(NSRange(location: from, length: to - from), part)) }
        /// Whether a name that ends here is followed by the sign for keys.
        func isKey(_ end: Int) -> Bool {
            guard let keySign else { return false }
            var at = end
            while at < s.count, Self.isSpace(s[at]) { at += 1 }
            return at < s.count && s[at] == keySign
        }
        scan: while i < s.count {
            let c = s[i]
            if c == Self.newline || Self.isSpace(c) { i += 1; continue }
            for mark in line where Self.matches(s, i, mark) {
                // "#" and ";" inside a word mean something else, as in "$#" or a color.
                if mark.count == 1, i > 0, !Self.isSpace(s[i - 1]), s[i - 1] != Self.newline { continue }
                let end = Self.lineEnd(s, i)
                add(i, end, .comment)
                i = end
                continue scan
            }
            if let block, Self.matches(s, i, block.0) {
                let end = Self.end(s, from: i + block.0.count, of: block.1)
                add(i, end, .comment)
                i = end
                continue
            }
            for quote in quotes where Self.matches(s, i, quote.mark) {
                var end = i + quote.mark.count
                while end < s.count {
                    if quote.escapes, s[end] == Self.backslash { end += 2; continue }
                    if Self.matches(s, end, quote.mark) { end += quote.mark.count; break }
                    if !quote.spansLines, s[end] == Self.newline { break }
                    end += 1
                }
                end = min(end, s.count)
                add(i, end, keysAreQuoted && isKey(end) ? .key : .string)
                i = end
                continue scan
            }
            if Self.isDigit(c) {
                var end = i + 1
                while end < s.count, Self.isDigit(s[end]) || Self.isLetter(s[end]) || s[end] == 46 && end + 1 < s.count && Self.isDigit(s[end + 1]) { end += 1 }
                add(i, end, .number)
                i = end
                continue
            }
            // "@main" and "#include" count as words of the language.
            let isSpecial = (c == 64 || c == 35) && i + 1 < s.count && Self.isLetter(s[i + 1])
            if Self.isLetter(c) || isSpecial {
                var end = i + 1
                // Keys may have a dash or a dot in them.
                while end < s.count, Self.isLetter(s[end]) || Self.isDigit(s[end]) || keySign != nil && (s[end] == 45 || s[end] == 46) { end += 1 }
                let word = String(decoding: s[i..<end], as: UTF16.self)
                if isKey(end) { add(i, end, .key) }
                else if isSpecial || keywords.contains(ignoresCase ? word.lowercased() : word) { add(i, end, .keyword) }
                else if hasTypes, c >= 65, c <= 90 { add(i, end, .type) }
                i = end
                continue
            }
            i += 1
        }
        return tokens
    }

    /// HTML and XML.
    private func tags(_ s: [UInt16]) -> [Token] {
        var tokens: [Token] = [], i = 0
        func add(_ from: Int, _ to: Int, _ part: Part) { if to > from { tokens.append(Token(NSRange(location: from, length: to - from), part)) } }
        let open = Array("<!--".utf16), close = Array("-->".utf16)
        while i < s.count {
            guard s[i] == 60 else { i += 1; continue }
            if Self.matches(s, i, open) { let end = Self.end(s, from: i + 4, of: close); add(i, end, .comment); i = end; continue }
            var end = i + 1
            while end < s.count, s[end] != 62, !Self.isSpace(s[end]), s[end] != Self.newline { end += 1 }
            add(i, end, .keyword)
            i = end
            while i < s.count, s[i] != 62 {
                if s[i] == 34 || s[i] == 39 {
                    let quote = s[i]
                    end = i + 1
                    while end < s.count, s[end] != quote { end += 1 }
                    end = min(end + 1, s.count)
                    add(i, end, .string)
                    i = end
                } else if Self.isLetter(s[i]) {
                    end = i
                    while end < s.count, Self.isLetter(s[end]) || Self.isDigit(s[end]) || s[end] == 45 || s[end] == 58 { end += 1 }
                    add(i, end, .key)
                    i = end
                } else { i += 1 }
            }
            if i < s.count { add(i, i + 1, .keyword); i += 1 }
        }
        return tokens
    }

    private func markdown(_ s: [UInt16]) -> [Token] {
        var tokens: [Token] = [], i = 0
        func add(_ from: Int, _ to: Int, _ part: Part) { tokens.append(Token(NSRange(location: from, length: to - from), part)) }
        let fence = Array("```".utf16)
        while i < s.count {
            let end = Self.lineEnd(s, i)
            var at = i
            while at < end, Self.isSpace(s[at]) { at += 1 }
            if Self.matches(s, at, fence) {
                var close = min(end + 1, s.count)
                while close < s.count {
                    let next = Self.lineEnd(s, close)
                    let isLast = s[close..<next].drop(while: Self.isSpace).starts(with: fence)
                    close = min(next + 1, s.count)
                    if isLast { close = next; break }
                }
                add(at, close, .string)
                i = close + 1
                continue
            }
            if at < end, s[at] == 35 { add(at, end, .keyword); i = end + 1; continue }
            if at < end, s[at] == 62 { add(at, end, .comment); i = end + 1; continue }
            if at + 1 < end, [45, 42, 43].contains(s[at]), Self.isSpace(s[at + 1]) { add(at, at + 1, .type); at += 1 }
            while at < end {
                if s[at] == 96, let close = s[(at + 1)..<end].firstIndex(of: 96) { add(at, close + 1, .string); at = close + 1 } else { at += 1 }
            }
            i = end + 1
        }
        return tokens
    }
}
