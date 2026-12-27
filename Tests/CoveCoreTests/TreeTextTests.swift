import Foundation
import Testing
@testable import CoveCore

struct TreeTextTests {
    /// Everything in one line, to compare: {a: 1, b: [x, y]}
    private func all(_ text: String, _ ending: String) -> String {
        let tree = TreeText(text, ending: ending)
        guard tree.badLine == nil else { return "bad \(tree.badLine!)" }
        func show(_ entry: Int) -> String {
            guard tree.holds(entry) else { return tree.value(entry) }
            let inside = tree.children(of: entry).map { child in (tree.name(child).map { $0 + ": " } ?? "") + show(child) }.joined(separator: ", ")
            return tree.kind(entry) == .object ? "{\(inside)}" : "[\(inside)]"
        }
        return show(TreeText.root)
    }
    private func change(_ text: String, _ ending: String, _ path: [String], to value: String) -> String? {
        let tree = TreeText(text, ending: ending)
        var entry = TreeText.root
        for part in path {
            let children = tree.children(of: entry)
            guard let next = Int(part).flatMap({ children.indices.contains($0) ? children[$0] : nil }) ?? children.first(where: { tree.name($0) == part }) else { return "no \(part)" }
            entry = next
        }
        return tree.changing(entry, to: value).map { (text as NSString).replacingCharacters(in: $0.range, with: $0.text) }
    }

    @Test func readsJSON() {
        #expect(all(#"{"a": 1, "b": [true, null, "x\n\"y\" \u00e9 😀"], "c": {}}"#, "json") == "{a: 1, b: [true, null, x\n\"y\" é 😀], c: {}}")
        #expect(all("[1, 2.5e3]", "json") == "[1, 2.5e3]" && all("", "json") == "{}")
        #expect(all("{\n\"a\": 1\n\"b\" 2}", "json") == "bad 3" && all("{\"a\": 1", "json") != "{a: 1}" && all("{} x", "json") == "bad 1" && all("{a: 1}", "json") == "bad 1")
        #expect(all("{\"a\":1}\n{\"a\":2}\n", "jsonl") == "[{a: 1}, {a: 2}]")
        #expect(all("// Hello\n{/* x */ a: 'it\\'s', b: .5, c: +0xFF, d: [1, 2,], }", "json5") == "{a: it's, b: .5, c: +0xFF, d: [1, 2]}" || all("{a: 'it\\'s', d: [1, 2,], }", "json5") == "{a: it's, d: [1, 2]}")
        #expect(TreeText(String(repeating: "[", count: 100_000), ending: "json").badLine == 1, "no crash with silly files")
    }

    @Test func readsMinecraft() {
        let quest = "{\n\tid: \"0A1B\"\n\ttasks: [{\n\t\tcount: 16L\n\t\titem: minecraft:stone\n\t}]\n\tlist: [I; 1, 2]\n\tx: -1.5d\n\tok: 1b\n}\n"
        #expect(all(quest.replacingOccurrences(of: "minecraft:stone", with: "\"minecraft:stone\""), "snbt") == "{id: 0A1B, tasks: [{count: 16L, item: minecraft:stone}], list: [1, 2], x: -1.5d, ok: 1b}")
        #expect(change("{a: 16L, b: stone}", "snbt", ["a"], to: "17") == "{a: 17L, b: stone}")
        #expect(change("{a: 16L, b: stone}", "snbt", ["a"], to: "2b") == "{a: 2b, b: stone}")
        #expect(change("{a: 16L, b: stone}", "snbt", ["b"], to: "dirt") == "{a: 16L, b: dirt}")
        #expect(change("{a: 16L, b: stone}", "snbt", ["b"], to: "two words") == "{a: 16L, b: \"two words\"}")
    }

    @Test func readsSections() {
        #expect(all("; note\n[Main]\nname = Cove \n path=C:\\x\n[Two]\nflag\n[Main]\nlater=1", "ini") == "{Main: {name: Cove, path: C:\\x, later: 1}, Two: {flag: }}")
        #expect(all("# x\na.b=1\nurl: http\\://x\nlong=one,\\\n  two\nempty=\n", "properties") == "{a.b: 1, url: http\\://x, long: one,\\\n  two, empty: }")
        #expect(all("a=x\\\\\nb=xy\\\\\nc=x\\\\\\\ny\nd=\\\\\n", "properties") == "{a: x\\\\, b: xy\\\\, c: x\\\\\\\ny, d: \\\\}")
        #expect(all("# Forge\ngeneral {\n    # comment\n    B:on=true\n    S:list <\n        one\n        two\n     >\n    \"my part\" {\n        I:n=3\n    }\n}\n", "cfg") == "{general: {on: true, list: [one, two], my part: {n: 3}}}")
        #expect(all("dir=C:\\Games\\\nlang=de", "ini") == "{dir: C:\\Games\\, lang: de}" && change("dir=C:\\Games\\\nlang=de", "ini", ["dir"], to: "D:\\") == "dir=D:\\\nlang=de")
        #expect(change("a=1\nb=2", "properties", ["a"], to: "x\\") == nil && change("a=1\nb=2", "properties", ["a"], to: "x\\\\") == "a=x\\\\\nb=2")
        let deep = 50_000
        #expect(TreeText(String(repeating: "a {\n", count: deep) + String(repeating: "}\n", count: deep), ending: "conf").badLine == 121)
        #expect(TreeText(Array(repeating: "a", count: deep).joined(separator: ".") + " = 1", ending: "toml").badLine == 1 && TreeText("[" + Array(repeating: "a", count: deep).joined(separator: ".") + "]", ending: "toml").badLine == 1)
        #expect(all("Host nas\n  Port 22\nserver {\n listen 80;\n}", "conf") == "{Host: nas, Port: 22, server: {listen: 80}}")
        #expect(all("general {\nx=1", "cfg") == "bad 2")
        #expect(all("{\"a\": 1}", "config") == "{a: 1}" && all("// first\n{\"a\": 1}", "config") == "{a: 1}" && all("<c><a k=\"v\">1</a></c>", "config") == "{c: {a: {k: v, 1}}}")
    }

    @Test func readsTOML() {
        let text = "top = 1 # note\n[a.b]\nx = \"q # \\\"\" # c\n'y z' = 'C:\\n'\nd = 1979-05-27 07:32:00\ne = 2.0E-5\nmany = [\n  1,\n  2, # two\n]\nin = { k = true }\nc.d = 5\n[[mods]]\nid = \"one\"\n[mods.more]\nz = 1\n[[mods]]\nid = \"two\"\n[mods.more]\nz = 2\nlong = \"\"\"\nfirst\nsecond\"\"\"\n"
        #expect(all(text, "toml") == "{top: 1, a: {b: {x: q # \", y z: C:\\n, d: 1979-05-27 07:32:00, e: 2.0E-5, many: [1, 2], in: {k: true}, c: {d: 5}}}, mods: [{id: one, more: {z: 1}}, {id: two, more: {z: 2, long: first\nsecond}}]}")
        #expect(all("a = 1\nb 2", "toml") == "bad 2" && all("a = 1 2", "toml") == "bad 1")
        #expect(change("a = 'x' # c", "toml", ["a"], to: "y\"z") == "a = 'y\"z' # c" && change("a = 'x'", "toml", ["a"], to: "it's") == "a = \"it's\"")
    }

    @Test func readsLists() {
        let text = "<?xml version=\"1.0\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://x\">\n<plist version=\"1.0\">\n<dict>\n\t<!-- <key>no</key> -->\n\t<key>A &amp; B</key>\n\t<string>x &lt; y</string>\n\t<key>on</key>\n\t<true/>\n\t<key>n</key>\n\t<integer>5</integer>\n\t<key>l</key>\n\t<array><string>a</string><string/><dict/></array>\n</dict>\n</plist>\n"
        #expect(all(text, "plist") == "{A & B: x < y, on: true, n: 5, l: [a, , {}]}")
        #expect(change(text, "plist", ["on"], to: "false") == text.replacingOccurrences(of: "<true/>", with: "<false/>"))
        #expect(change(text, "plist", ["A & B"], to: "\"1\" & <2>") == text.replacingOccurrences(of: "x &lt; y", with: "&quot;1&quot; &amp; &lt;2&gt;"))
        #expect(change(text, "plist", ["n"], to: "5.5") == nil && change(text, "plist", ["n"], to: "six") == nil && change(text, "plist", ["n"], to: "-6") == text.replacingOccurrences(of: ">5<", with: ">-6<"))
        #expect(all("<plist><dict><key>a</key></dict></plist>", "plist") == "bad 1" && all("<html></html>", "plist") == "bad 1")
    }

    /// Comments, order and spelling of everything else stay. What does not fit is refused.
    @Test func changesOnlyOneValue() {
        let text = "{\n  // keep me\n  \"a\" : 1.50,\n  \"b\": \"x\", \"c\": [true, 'q']\n}"
        #expect(change(text, "json5", ["a"], to: "2") == text.replacingOccurrences(of: "1.50", with: "2"))
        #expect(change(text, "json5", ["b"], to: "a\"b\\\n") == text.replacingOccurrences(of: "\"x\"", with: "\"a\\\"b\\\\\\n\""))
        #expect(change(text, "json5", ["c", "0"], to: "false") == text.replacingOccurrences(of: "true", with: "false"))
        #expect(change(text, "json5", ["c", "1"], to: "it's") == text.replacingOccurrences(of: "'q'", with: "'it\\'s'"))
        #expect(change(text, "json5", ["a"], to: "two") == nil && change(text, "json5", ["c", "0"], to: "maybe") == nil && change(text, "json5", ["a"], to: "1.50") == nil)
        #expect(change("{\"a\": 1}", "json", ["a"], to: "0x10") == nil && change("{\"a\": 1}", "json", ["a"], to: "01") == nil)
        #expect(change("[x]\r\na = 1 \r\nb=2\r\n", "ini", ["x", "a"], to: "hello you") == "[x]\r\na = hello you \r\nb=2\r\n")
        #expect(change("a=\nb=2", "ini", ["a"], to: "1") == "a=1\nb=2" && change("a=1\nb=2", "ini", ["a"], to: "") == "a=\nb=2" && change("a=1", "ini", ["a"], to: "1\n2") == nil)
        #expect(change("flag\nb=2", "ini", ["flag"], to: "1") == nil)
    }

    /// A value that fits in its place but would mean something else there is refused. Everything else can still be typed.
    @Test func refusesWhatWouldBreakTheFile() {
        let date = "a = 1\nday = 1979-05-27\n"
        for odd in ["T1", ":1", "-5-5", "1 2"] { #expect(change(date, "toml", ["day"], to: odd) == nil, "\(odd)") }
        #expect(change(date, "toml", ["day"], to: "1980-01-02") == "a = 1\nday = 1980-01-02\n")
        for ending in ["ini", "cfg", "conf", "properties"] {
            #expect(change("a=1\nb=2\n", ending, ["a"], to: "x {") == nil && change("a=1\nb=2\n", ending, ["a"], to: "x <") == nil, "\(ending)")
            #expect(change("a=1\nb=2\n", ending, ["a"], to: "\"q\"") == "a=\"q\"\nb=2\n" && change("a=1\nb=2\n", ending, ["a"], to: "x > y") == "a=x > y\nb=2\n")
        }
        #expect(change("server {\n proxy_pass x;\n}\n", "conf", ["server", "proxy_pass"], to: "http://a:80/?b=c") == "server {\n proxy_pass http://a:80/?b=c;\n}\n")
        #expect(change("<c><a k=\"v\">1</a></c>", "config", ["c", "a", "1"], to: "") == "<c><a k=\"v\"></a></c>")
    }

    @Test func searches() {
        let tree = TreeText("{\"Müller\": {\"x\": 1, \"y\": [\"nah\", \"FERN\"]}, \"z\": 2}", ending: "json")
        let result = tree.search("fern")
        #expect(result.found.count == 1 && result.shown.count == 3)
        #expect(tree.search("muller").found.count == 1 && tree.search("nothing").shown.isEmpty)
    }

    @Test func knowsItsFiles() {
        for name in ["a.json", "b.SNBT", "c.json5", "d.config", "e.plist", "f.toml", "g.cfg", "h.properties"] { #expect(TreeText.isTree(URL(filePath: "/x/" + name))) }
        for name in ["a.txt", "b.md", "c.csv", "d.swift", "e"] { #expect(!TreeText.isTree(URL(filePath: "/x/" + name))) }
    }

    @Test func isFast() {
        let text = "[" + (0..<100_000).map { "{\"id\": \($0), \"name\": \"Eintrag \($0)\", \"on\": true}" }.joined(separator: ",\n") + "]"
        let clock = ContinuousClock()
        var tree = TreeText("", ending: "json")
        let reading = clock.measure { tree = TreeText(text, ending: "json") }, finding = clock.measure { #expect(tree.search("Eintrag 9999").found.count == 11) }
        #expect(tree.count == 400_001 && reading < .seconds(20))
        print("TIMES \(text.utf8.count / 1_000_000) MB read \(reading), searched \(finding)")
    }
}
