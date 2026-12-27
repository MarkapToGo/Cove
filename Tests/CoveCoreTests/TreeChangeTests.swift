import Foundation
import Testing
@testable import CoveCore

struct TreeChangeTests {
    private func find(_ tree: TreeText, _ path: String) -> Int {
        path.split(separator: "/").reduce(TreeText.root) { now, part in
            let inside = tree.children(of: now)
            return inside.first { tree.name($0) == String(part) } ?? Int(part).map { inside[$0] } ?? -1
        }
    }
    private func apply(_ change: TableText.Change?, _ text: String) -> String? { change.map { (text as NSString).replacingCharacters(in: $0.range, with: $0.text) } }
    private func delete(_ text: String, _ ending: String, _ path: String) -> String? { let tree = TreeText(text, ending: ending); return apply(tree.deleting(find(tree, path)), text) }
    private func rename(_ text: String, _ ending: String, _ path: String, _ name: String) -> String? { let tree = TreeText(text, ending: ending); return apply(tree.renaming(find(tree, path), to: name), text) }
    private func add(_ text: String, _ ending: String, _ kind: TreeText.New, to holder: String = "", after sibling: String? = nil) -> String? {
        let tree = TreeText(text, ending: ending), added = tree.adding(kind, named: "neu", to: find(tree, holder), after: sibling.map { find(tree, $0) })
        guard let added, let new = apply(added.change, text) else { return nil }
        let made = TreeText(new, ending: ending), there = added.path.reduce(TreeText.root) { made.children(of: $0)[$1] }
        let kinds: [TreeText.New: TreeText.Kind] = [.text: .text, .number: .number, .word: .word, .object: .object, .list: .list]
        #expect(made.kind(there) == kinds[kind], "\(new)")
        return new
    }

    private let json = "{\n  \"a\": 1,\n  \"b\": {\n    \"c\": [1, 2, 3]\n  },\n  \"d\": \"x\"\n}\n"
    private let json5 = "{\n  // Der Name\n  name: 'Cove', // oben\n\n  /* Wie viele\n     davon */\n  zahl: 5,\n  # Liste\n  list: [\n    1,\n    2, // zwei\n  ],\n}\n"
    private let snbt = "{\n\tid: \"A\"\n\ttasks: [{\n\t\tcount: 16L\n\t\titem: \"stein\"\n\t}]\n\tx: 1.5d\n}\n"
    private let toml = "# Kopf\ntitle = \"T\" # der Titel\n\n# Der Server\n[server]\n# Welcher Port\n#Range: 1 ~ 9\nport = 5\nspieler = [\"a\", \"b\"]\npunkt = { x = 1, y = 2 }\n\n[server.tief]\nan = true\n\n[[mod]]\nid = \"eins\"\n\n[[mod]]\nid = \"zwei\"\n"
    private let ini = "; Allgemein\n[Allgemein]\n; Sprache\nsprache=de\n# Größe\ngröße = 13\n\n[Fenster]\nbreite=940\n"
    private let forge = "# Datei\n\ngeneral {\n    # An oder aus\n    B:an=true\n    S:namen <\n        eins\n        zwei\n     >\n}\n"

    @Test func tellsComments() {
        func note(_ text: String, _ ending: String, _ path: String) -> String? { let tree = TreeText(text, ending: ending); return tree.note(find(tree, path)) }
        #expect(note(json5, "json5", "name") == "Der Name\noben" && note(json5, "json5", "zahl") == "Wie viele\ndavon" && note(json5, "json5", "list") == "Liste" && note(json5, "json5", "list/0") == nil && note(json5, "json5", "list/1") == "zwei")
        #expect(note(toml, "toml", "title") == "Kopf\nder Titel" && note(toml, "toml", "server") == "Der Server" && note(toml, "toml", "server/port") == "Welcher Port\nRange: 1 ~ 9" && note(toml, "toml", "server/spieler") == nil && note(toml, "toml", "server/punkt/x") == nil)
        #expect(note(ini, "ini", "Allgemein") == "Allgemein" && note(ini, "ini", "Allgemein/sprache") == "Sprache" && note(ini, "ini", "Fenster") == nil)
        #expect(note(forge, "cfg", "general/an") == "An oder aus" && note(forge, "cfg", "general") == nil)
        #expect(note("<plist version=\"1.0\">\n<dict>\n\t<!-- Hinweis -->\n\t<key>a</key>\n\t<string>b</string>\n</dict>\n</plist>", "plist", "a") == "Hinweis")
        #expect(!TreeText(json, ending: "json").hasNotes() && TreeText(json5, ending: "json5").hasNotes() && !TreeText(snbt, ending: "snbt").hasNotes())
        #expect(note("{a: 1, b: 2} // c", "json5", "b") == nil)
    }

    @Test func previews() {
        let tree = TreeText(snbt, ending: "snbt")
        #expect(tree.preview(find(tree, "tasks/0")) == "count: 16L, item: stein" && tree.preview(find(tree, "tasks")) == "stein" && tree.preview(TreeText.root) == "id: A, tasks, x: 1.5d")
        let long = TreeText("[" + (1...500).map(String.init).joined(separator: ",") + "]", ending: "json").preview(0, longest: 20)
        #expect(long.hasPrefix("1, 2, 3") && long.hasSuffix(", …") && long.count < 40)
    }

    @Test func deletes() {
        #expect(delete(json, "json", "a") == json.replacingOccurrences(of: "  \"a\": 1,\n", with: ""))
        #expect(delete(json, "json", "d") == "{\n  \"a\": 1,\n  \"b\": {\n    \"c\": [1, 2, 3]\n  }\n}\n")
        #expect(delete(json, "json", "b") == "{\n  \"a\": 1,\n  \"d\": \"x\"\n}\n")
        #expect(delete(json, "json", "b/c/0") == json.replacingOccurrences(of: "[1, 2, 3]", with: "[2, 3]") && delete(json, "json", "b/c/2") == json.replacingOccurrences(of: "[1, 2, 3]", with: "[1, 2]"))
        #expect(delete("{\"a\":1}", "json", "a") == "{}" && delete("{\"a\":1,\"b\":2}", "json", "b") == "{\"a\":1}")
        #expect(delete(json5, "json5", "name") == json5.replacingOccurrences(of: "  // Der Name\n  name: 'Cove', // oben\n", with: ""))
        #expect(delete(json5, "json5", "zahl") == json5.replacingOccurrences(of: "  /* Wie viele\n     davon */\n  zahl: 5,\n", with: ""))
        #expect(delete(snbt, "snbt", "x") == snbt.replacingOccurrences(of: "\tx: 1.5d\n", with: "") && delete(snbt, "snbt", "tasks/0/count") == snbt.replacingOccurrences(of: "\t\tcount: 16L\n", with: ""))
        #expect(delete("{\"id\":1}\n{\"id\":2}\n", "jsonl", "0") == "{\"id\":2}\n")
        #expect(delete(toml, "toml", "server/port") == toml.replacingOccurrences(of: "# Welcher Port\n#Range: 1 ~ 9\nport = 5\n", with: ""))
        #expect(delete(toml, "toml", "server/punkt/y") == toml.replacingOccurrences(of: ", y = 2 }", with: " }") && delete(toml, "toml", "server/spieler/0") == toml.replacingOccurrences(of: "\"a\", ", with: ""))
        #expect(delete(toml, "toml", "server") == "# Kopf\ntitle = \"T\" # der Titel\n\n[[mod]]\nid = \"eins\"\n\n[[mod]]\nid = \"zwei\"\n")
        #expect(delete(toml, "toml", "server/tief") == toml.replacingOccurrences(of: "[server.tief]\nan = true\n\n", with: "") && delete(toml, "toml", "mod/0") == toml.replacingOccurrences(of: "[[mod]]\nid = \"eins\"\n\n", with: ""))
        #expect(delete("[a]\nx = 1\n[b]\ny = 1\n[a.c]\nz = 1\n", "toml", "a") == nil, "in two places of the file")
        #expect(delete(ini, "ini", "Allgemein") == "[Fenster]\nbreite=940\n" && delete(ini, "ini", "Fenster/breite") == ini.replacingOccurrences(of: "breite=940\n", with: ""))
        #expect(delete(forge, "cfg", "general/namen/0") == forge.replacingOccurrences(of: "        eins\n", with: "") && delete(forge, "cfg", "general/namen") == "# Datei\n\ngeneral {\n    # An oder aus\n    B:an=true\n}\n")
        let list = "<plist version=\"1.0\">\n<dict>\n\t<key>a</key>\n\t<string>b</string>\n\t<key>c</key>\n\t<array>\n\t\t<string/>\n\t\t<true/>\n\t</array>\n</dict>\n</plist>\n"
        #expect(delete(list, "plist", "a") == list.replacingOccurrences(of: "\t<key>a</key>\n\t<string>b</string>\n", with: "") && delete(list, "plist", "c/0") == list.replacingOccurrences(of: "\t\t<string/>\n", with: "") && delete(list, "plist", "c/1") == list.replacingOccurrences(of: "\t\t<true/>\n", with: ""))
        #expect(delete("<a><b>1</b></a>", "config", "a/b") == nil)
    }

    /// Lines that end with a ";", as nginx wants them.
    @Test func keepsTheSignAtTheEnd() {
        let nginx = "user www;\nhttp {\n    server {\n        listen 80;\n        server_name a.de; # der Name\n    }\n}\n"
        #expect(delete(nginx, "conf", "http/server/listen") == nginx.replacingOccurrences(of: "        listen 80;\n", with: ""))
        #expect(delete(nginx, "conf", "user") == nginx.replacingOccurrences(of: "user www;\n", with: ""))
        #expect(add(nginx, "conf", .number, to: "http/server", after: "http/server/listen") == nginx.replacingOccurrences(of: "80;\n", with: "80;\n        neu 0;\n"))
        #expect(add(nginx, "conf", .number, to: "http")?.contains("    neu 0;\n") == true, "written like the rest of the file")
        #expect(add(nginx, "conf", .word, after: "user") == nginx.replacingOccurrences(of: "www;\n", with: "www;\nneu false;\n"))
        let own = add(nginx, "conf", .text, to: "http/server", after: "http/server/listen") ?? "", tree = TreeText(own, ending: "conf")
        #expect(own.contains("80;\n        neu ;\n") && tree.value(find(tree, "http/server/neu")) == "" && tree.value(find(tree, "user")) == "www")
        // In other files the sign belongs to the value or starts a comment.
        #expect(delete("a=1;\nb=2\n", "ini", "a") == "b=2\n" && add("a=1;\n", "ini", .number, after: "a") == "a=1;\nneu=0\n")
    }

    @Test func renames() {
        #expect(rename(json, "json", "a", "ä \"b\"") == json.replacingOccurrences(of: "\"a\"", with: "\"ä \\\"b\\\"\"") && rename(json, "json", "a", "d") == nil && rename(json, "json", "a", "") == nil)
        #expect(rename(json5, "json5", "zahl", "anzahl") == json5.replacingOccurrences(of: "zahl:", with: "anzahl:") && rename(json5, "json5", "zahl", "a b") == json5.replacingOccurrences(of: "zahl:", with: "\"a b\":"))
        #expect(rename(toml, "toml", "server/port", "tor") == toml.replacingOccurrences(of: "port =", with: "tor =") && rename(toml, "toml", "server/tief", "x y") == toml.replacingOccurrences(of: "server.tief", with: "server.\"x y\""))
        #expect(rename(toml, "toml", "server", "s") == nil, "the name stands in two places")
        #expect(rename(ini, "ini", "Allgemein/sprache", "language") == ini.replacingOccurrences(of: "sprache=", with: "language=") && rename(ini, "ini", "Allgemein/sprache", "a=b") == nil && rename(ini, "ini", "Allgemein/sprache", "#x") == nil)
        #expect(rename(forge, "cfg", "general/an", "aus") == forge.replacingOccurrences(of: "B:an", with: "B:aus"))
    }

    @Test func adds() {
        #expect(add(json, "json", .text) == json.replacingOccurrences(of: "\"x\"\n", with: "\"x\",\n  \"neu\": \"\"\n") && add(json, "json", .number, after: "a") == json.replacingOccurrences(of: "1,\n  \"b", with: "1,\n  \"neu\": 0,\n  \"b"))
        #expect(add(json, "json", .object, to: "b/c", after: "b/c/0") == json.replacingOccurrences(of: "[1, 2", with: "[1, {}, 2"))
        #expect(add("{}", "json", .word) == "{\"neu\": false}" || add("{}", "json", .word) == "{ \"neu\": false }")
        #expect(add("", "json", .list) == "{\n  \"neu\": []\n}\n" && add("{\n  \"a\": {}\n}\n", "json", .text, to: "a") == "{\n  \"a\": {\n    \"neu\": \"\"\n  }\n}\n")
        #expect(add("{\n  \"neu\": 1\n}", "json", .text) == "{\n  \"neu\": 1,\n  \"neu2\": \"\"\n}")
        #expect(add(json5, "json5", .text, after: "name") == json5.replacingOccurrences(of: "// oben\n", with: "// oben\n  neu: \"\",\n") && add(json5, "json5", .number, to: "list") == json5.replacingOccurrences(of: "// zwei\n", with: "// zwei\n    0,\n"))
        #expect(add(snbt, "snbt", .word) == snbt.replacingOccurrences(of: "1.5d\n", with: "1.5d\n\tneu: false\n") && add(snbt, "snbt", .text, after: "id") == snbt.replacingOccurrences(of: "\"A\"\n", with: "\"A\"\n\tneu: \"\"\n"))
        #expect(add(toml, "toml", .text) == toml.replacingOccurrences(of: "# der Titel\n", with: "# der Titel\nneu = \"\"\n") && add(toml, "toml", .word, to: "server") == toml.replacingOccurrences(of: "y = 2 }\n", with: "y = 2 }\nneu = false\n"))
        #expect(add(toml, "toml", .number, to: "server", after: "server/port") == toml.replacingOccurrences(of: "port = 5\n", with: "port = 5\nneu = 0\n") && add(toml, "toml", .number, to: "server/punkt") == toml.replacingOccurrences(of: "y = 2 }", with: "y = 2, neu = 0 }"))
        #expect(add(toml, "toml", .object) == toml + "\n[neu]\n" && add(toml, "toml", .text, to: "mod/0") == toml.replacingOccurrences(of: "\"eins\"\n", with: "\"eins\"\nneu = \"\"\n") && add(toml, "toml", .text, to: "mod") == nil)
        #expect(add("[a]\n[b]\nx = 1\n", "toml", .word, to: "a") == "[a]\nneu = false\n[b]\nx = 1\n" && add("[a]\nx = 1\n", "toml", .word) == "neu = false\n\n[a]\nx = 1\n")
        #expect(add(ini, "ini", .number, to: "Allgemein") == ini.replacingOccurrences(of: "= 13\n", with: "= 13\nneu = 0\n") && add(ini, "ini", .object) == ini + "\n[neu]\n" && add("a=1", "properties", .text) == "a=1\nneu=")
        #expect(add(forge, "cfg", .number, to: "general", after: "general/an") == forge.replacingOccurrences(of: "B:an=true\n", with: "B:an=true\n    I:neu=0\n") && add(forge, "cfg", .text, to: "general/namen") == forge.replacingOccurrences(of: "        zwei\n", with: "        zwei\n        neu\n"))
        let list = "<plist version=\"1.0\">\n<dict>\n\t<key>a</key>\n\t<string>b</string>\n\t<key>c</key>\n\t<array/>\n</dict>\n</plist>\n"
        #expect(add(list, "plist", .number, after: "a") == list.replacingOccurrences(of: "b</string>\n", with: "b</string>\n\t<key>neu</key>\n\t<integer>0</integer>\n") && add(list, "plist", .object, to: "c") == list.replacingOccurrences(of: "<array/>", with: "<array>\n\t\t<dict/>\n\t</array>"))
    }
}
