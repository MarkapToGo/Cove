import Foundation
import Testing
@testable import CoveCore

struct TableTextTests {
    private func all(_ table: TableText) -> [[String]] { (0..<table.count).map { row in (0..<table.cells(in: row)).map { table.value(row, $0) } } }
    private func apply(_ change: TableText.Change?, to text: String) -> String {
        change.map { (text as NSString).replacingCharacters(in: $0.range, with: $0.text) } ?? text
    }

    @Test func readsCells() {
        #expect(all(TableText("a,b\n1,2\n")) == [["a", "b"], ["1", "2"]])
        #expect(all(TableText("a,b\r\n1,2")) == [["a", "b"], ["1", "2"]])
        #expect(all(TableText("a,\"b, \"\"c\"\"\nd\",e\n,,")) == [["a", "b, \"c\"\nd", "e"], ["", "", ""]])
        #expect(all(TableText("a,b\n\n1,2")) == [["a", "b"], [""], ["1", "2"]])
        #expect(all(TableText("a,5\" pipe\nb,c")) == [["a", "5\" pipe"], ["b", "c"]])
        #expect(all(TableText("ä,😀\n日本,é")) == [["ä", "😀"], ["日本", "é"]])
        #expect(all(TableText("a,\"never closed\nb,c")) == [["a", "never closed\nb,c"]])
        #expect(TableText("").count == 0 && TableText("").width == 0)
        #expect(all(TableText("one")) == [["one"]])
        #expect(TableText("a,b,c\n1\n1,2").width == 3)
    }

    @Test func findsTheSeparator() {
        #expect(TableText("a;b\n1,5;2,5\n3,5;4,5").separator == ";")
        #expect(TableText("1,5;2,5;3\n1,5;2,5;3").separator == ";")
        #expect(TableText("a\tb\n1\t2").separator == "\t")
        #expect(TableText("a|b\n1|2").separator == "|")
        #expect(TableText("name,note\nx,a; b\ny,c\nz,d").separator == ",")
        #expect(TableText("Report\nname,note\nx,a\ny,c").separator == ",")
        let excel = TableText("sep=|\r\na,b|c\r\n1|2")
        #expect(excel.separator == "|" && all(excel) == [["a,b", "c"], ["1", "2"]])
        #expect(TableText("a;b,c", separator: ",").value(0, 0) == "a;b")
    }

    @Test func findsTitles() {
        #expect(TableText("Name,Age\nAnna,31").looksTitled)
        #expect(!TableText("Anna,31\nBen,40").looksTitled)
        #expect(!TableText("Name,\nAnna,31").looksTitled)
        #expect(!TableText("Name,Age").looksTitled)
        #expect(!TableText("a,a\n1,2").looksTitled)
    }

    /// Everything around the changed cell stays as it was, odd spelling included.
    @Test func changesOneCell() {
        let text = "a, \"b\" ,\"c\"\r\n😀,2\n\"x\"\"y\",3,"
        let table = TableText(text)
        #expect(apply(table.changing(1, 1, to: "7"), to: text) == "a, \"b\" ,\"c\"\r\n😀,7\n\"x\"\"y\",3,")
        #expect(apply(table.changing(0, 2, to: "d"), to: text) == "a, \"b\" ,\"d\"\r\n😀,2\n\"x\"\"y\",3,", "quotes stay")
        #expect(apply(table.changing(1, 1, to: "1,\"2\""), to: text).contains("😀,\"1,\"\"2\"\"\"\n"))
        #expect(apply(table.changing(1, 2, to: "new"), to: text).contains("😀,2,new\n"), "a short row is filled up")
        #expect(apply(table.changing(2, 2, to: "end"), to: text).hasSuffix("3,end"))
        #expect(table.changing(2, 0, to: "x\"y") == nil && table.changing(1, 2, to: "") == nil, "no change")
        #expect(table.changing(9, 0, to: "x") == nil)
        // No row gets lost: an empty last line would not count, and "sep=" in the first one is a word to Excel.
        for (text, row) in [("a\nb", 1), ("a", 0), ("a\r\n\"b\"", 1)] {
            let table = TableText(text), new = TableText(apply(table.changing(row, 0, to: ""), to: text), separator: table.separator)
            #expect(new.count == table.count && new.value(row, 0) == "")
        }
        #expect(apply(TableText("a\nb\n").changing(1, 0, to: ""), to: "a\nb\n") == "a\n\n")
        let told = TableText(apply(TableText("a\nb\n").changing(0, 0, to: "sep=;"), to: "a\nb\n"))
        #expect(told.count == 2 && told.value(0, 0) == "sep=;")
        for odd in ["x,\u{301}y", "x\"\u{301}y"] {
            let new = TableText(apply(table.changing(1, 1, to: odd), to: text), separator: ",")
            #expect(new.value(1, 1) == odd && new.cells(in: 1) == 2, "signs with an accent on them")
        }
    }

    @Test func addsAndDeletesRows() {
        for (text, last) in [("a,b\n1,2\n3,4\n", "a,b\n1,2\n3,4\n,\n"), ("a,b\n1,2\n3,4", "a,b\n1,2\n3,4\n,"), ("a,b\r\n1,2\r\n3,4", "a,b\r\n1,2\r\n3,4\r\n,")] {
            let table = TableText(text), end = text.utf8.contains(13) ? "\r\n" : "\n"
            #expect(apply(table.addingRow(below: 2), to: text) == last)
            #expect(TableText(last).count == 4)
            #expect(apply(table.addingRow(below: 0), to: text) == "a,b\(end),\(end)" + text.dropFirst(4))
        }
        let text = "a,b\n1,2\n3,4\n5,6", table = TableText(text)
        #expect(apply(table.deleting([1]), to: text) == "a,b\n3,4\n5,6")
        #expect(apply(table.deleting([3]), to: text) == "a,b\n1,2\n3,4")
        #expect(apply(table.deleting([1, 3]), to: text) == "a,b\n3,4")
        #expect(apply(TableText(text + "\n").deleting([1, 3]), to: text + "\n") == "a,b\n3,4\n")
        #expect(apply(table.deleting([0, 1, 2, 3]), to: text) == "")
        let windows = "a,b\r\n1,2\r\n3,4"
        #expect(apply(TableText(windows).deleting([0, 2]), to: windows) == "1,2")
        #expect(table.deleting([]) == nil && table.deleting([7]) == nil)
        // A single column, where an empty line is a row.
        for text in ["a\nb", "a\nb\n"] { #expect(all(TableText(apply(TableText(text).addingRow(below: 1), to: text))) == [["a"], ["b"], [""]]) }
    }

    @Test func sortsAndFinds() {
        func column(_ values: [String], up: Bool = true, separator: String = ";") -> [String] {
            let table = TableText(values.map { $0 + separator + "x" }.joined(separator: "\n"))
            return table.sorted(Array(0..<table.count), by: 0, ascending: up).map { table.value($0, 0) }
        }
        #expect(column(["10", "9", "", "100"]) == ["9", "10", "100", ""])
        #expect(column(["10", "9", "", "100"], up: false) == ["100", "10", "9", ""])
        #expect(column(["1.234,50 €", "99,00 €", "-3,20 €"]) == ["-3,20 €", "99,00 €", "1.234,50 €"])
        #expect(column(["1.234", "2,5", "900"]) == ["2,5", "900", "1.234"])
        #expect(column(["1.234", "2.5", "900"], separator: "\t") == ["1.234", "2.5", "900"])
        #expect(column(["24.12.2026", "01.02.2027", "31.12.2025"]) == ["31.12.2025", "24.12.2026", "01.02.2027"])
        #expect(column(["2026-12-24 10:00", "2026-12-24 09:00", "2025-01-01"]) == ["2025-01-01", "2026-12-24 09:00", "2026-12-24 10:00"])
        #expect(column(["b", "Ä", "a10", "a9"]) == ["Ä", "a9", "a10", "b"])
        let table = TableText("Name,Ort\nJosé,\"Köln, Süd\"\nAnna,Bonn")
        #expect(table.rows([1, 2], containing: "jose") == [1] && table.rows([1, 2], containing: "KOLN, s") == [1] && table.rows([1, 2], containing: ",").count == 1)
        #expect(TableText("a,b\n1,x\n2,y").numbers(in: 0, of: [1, 2]) != nil && TableText("a,b\n1,x\n2,y").numbers(in: 1, of: [1, 2]) == nil)
    }

    /// Many random changes: always the wanted cell, and never another one.
    @Test func neverTouchesOtherCells() {
        var random = SystemRandomNumberGenerator()
        let pieces = ["", "a", "1,5", "x;y", "\"", "zwei\nZeilen", " leer ", "😀", "ü", "\"\"", "\t"]
        for separator in [",", ";", "\t"] {
            for end in ["\n", "\r\n"] {
                var rows = (0..<8).map { _ in (0..<4).map { _ in pieces.randomElement(using: &random)! } }
                rows[0] = ["A", "B", "C", "D"]
                var text = rows.map { $0.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: separator) }.joined(separator: end)
                for _ in 0..<150 {
                    let table = TableText(text, separator: Character(separator))
                    #expect(all(table) == rows)
                    guard all(table) == rows else { return }
                    let row = Int.random(in: 0..<rows.count, using: &random), column = Int.random(in: 0..<4, using: &random)
                    switch Int.random(in: 0..<8, using: &random) {
                    case 0 where rows.count > 3: text = apply(table.deleting([row]), to: text); rows.remove(at: row)
                    case 1: text = apply(table.addingRow(below: row), to: text); rows.insert(["", "", "", ""], at: row + 1)
                    default:
                        let value = pieces.randomElement(using: &random)!
                        text = apply(table.changing(row, column, to: value), to: text)
                        rows[row][column] = value
                    }
                }
            }
        }
    }

    @Test func closesAnOpenQuote() throws {
        func after(_ text: String, _ make: (TableText) -> TableText.Change?) throws -> String {
            let change = try #require(make(TableText(text, separator: ",")))
            return (text as NSString).replacingCharacters(in: change.range, with: change.text)
        }
        // The last cell has no quote at its end. What is added must not become a part of it.
        #expect(try after("a,b\n1,\"open\n") { $0.addingRow(below: 1) } == "a,b\n1,\"open\n\"\n,")
        #expect(try after("a,b\n\"open") { $0.changing(1, 1, to: "x") } == "a,b\n\"open\",x")
        #expect(try after("a\n\"say \"\"") { $0.addingRow(below: 1) } == "a\n\"say \"\"\"\n\n")
        // One that is closed stays as it is.
        #expect(try after("a,b\n1,\"x\"") { $0.addingRow(below: 1) } == "a,b\n1,\"x\"\n,")
    }

    @Test func isFast() {
        let text = "Name;Betrag;Ort\n" + (0..<200_000).map { "Kunde \($0);\($0 % 977),50;\"Ort \($0 % 31)\"\n" }.joined()
        let clock = ContinuousClock()
        var table = TableText("")
        let reading = clock.measure { table = TableText(text) }
        let rows = Array(1..<table.count)
        var sorted: [Int] = [], found: [Int] = []
        let sorting = clock.measure { sorted = table.sorted(rows, by: 1, ascending: true) }
        let finding = clock.measure { found = table.rows(rows, containing: "kunde 1999") }
        #expect(table.count == 200_001 && table.width == 3 && sorted.count == 200_000 && found.count == 111)
        print("200,000 rows, \(text.utf8.count / 1_000_000) MB: read \(reading), sorted \(sorting), searched \(finding)")
    }
}
