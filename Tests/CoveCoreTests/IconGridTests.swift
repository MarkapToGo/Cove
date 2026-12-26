import CoreGraphics
import Foundation
import Testing
@testable import CoveCore

struct IconGridTests {
    let cell = CGSize(width: 100, height: 120)

    @Test(arguments: [10, 100, 333, 624, 1000, 2500] as [CGFloat])
    func cellsNeverOverlapAndStayInside(width: CGFloat) {
        let grid = IconGrid(count: 50, width: width, cell: cell)
        let frames = (0..<50).map(grid.frame)
        for a in 0..<50 { for b in (a + 1)..<50 { #expect(!frames[a].insetBy(dx: 1, dy: 1).intersects(frames[b])) } }
        #expect(frames.allSatisfy { $0.minX >= 0 && $0.maxY <= grid.height })
        if width > 200 { #expect(frames.allSatisfy { $0.maxX <= width }) }
    }

    @Test func findsExactlyTheVisibleRows() {
        let grid = IconGrid(count: 53, width: 624, cell: cell)
        #expect(grid.columns == 6)
        for y in stride(from: -50 as CGFloat, to: grid.height + 200, by: 37) {
            let area = CGRect(x: 0, y: y, width: 624, height: 300)
            let found = grid.indexes(in: area)
            for index in 0..<53 where grid.frame(index).intersects(area) { #expect(found.contains(index)) }
        }
        #expect(IconGrid(count: 0, width: 624, cell: cell).indexes(in: CGRect(x: 0, y: 0, width: 600, height: 600)).isEmpty)
    }

    @Test func arrowKeys() {
        // 0 1 2 3 4 5
        // 6 7 8
        let grid = IconGrid(count: 9, width: 624, cell: cell)
        #expect(grid.next(from: 0, .left) == 0)
        #expect(grid.next(from: 5, .right) == 6, "continues in the next row")
        #expect(grid.next(from: 8, .right) == 8)
        #expect(grid.next(from: 1, .down) == 7)
        #expect(grid.next(from: 5, .down) == 8, "nothing right below: end of the last row")
        #expect(grid.next(from: 7, .down) == 7)
        #expect(grid.next(from: 7, .up) == 1)
        #expect(grid.next(from: 3, .up) == 3)
    }

    @Test func typing() {
        let names = ["Zebra.txt", "Äpfel", "apfelmus.pdf", "Birne", "10 Dinge"]
        let start = Date(timeIntervalSince1970: 0)
        var typing = TypeSelect()
        #expect(typing.type("b", in: names, at: start) == 3)
        #expect(typing.isTyping(at: start + 0.5))
        #expect(typing.type("a", in: names, at: start + 5) == 1, "a pause starts over, and accents do not matter")
        #expect(typing.type("pfelm", in: names, at: start + 5.3) == 2)
        #expect(typing.type("c", in: names, at: start + 20) == 0, "no match: the next name in the alphabet")
        #expect(typing.type("zz", in: names, at: start + 40) == nil)
        #expect(typing.type("x", in: [], at: start + 60) == nil)
    }
}
