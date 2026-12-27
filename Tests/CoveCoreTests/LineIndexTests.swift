import Foundation
import Testing
@testable import CoveCore

struct LineIndexTests {
    @Test func findsLines() {
        #expect(LineIndex("").count == 1 && LineIndex("a").count == 1 && LineIndex("a\n").count == 2)
        let index = LineIndex("ä😀\nb\r\nc\r\n\rd")
        #expect(index.starts == [0, 4, 7, 10, 11])
        #expect([0, 3, 4, 6, 7, 10, 11, 12, 99].map(index.line) == [1, 1, 2, 2, 3, 4, 5, 5, 5])
    }

    @Test func isFast() {
        // As it comes out of a text view, which is not a Swift text.
        let text = NSMutableString(string: String(repeating: "let größe = 42 // Zeile\n", count: 400_000)) as String
        var index = LineIndex("")
        let time = ContinuousClock().measure { index = LineIndex(text) }
        #expect(index.count == 400_001 && time < .seconds(3))
        print("TIMES 400,000 lines: \(time)")
    }
}
