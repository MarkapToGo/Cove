import Foundation
import Testing
@testable import CoveCore

@Suite struct FolderUseTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private func ago(days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    @Test func oftenUsedAndJustOpenedBothShow() {
        var use = FolderUse()
        for day in 1...9 { for name in ["/a", "/b", "/c"] { use.visit(name, at: ago(days: Double(day)).addingTimeInterval(name == "/a" ? 50 : name == "/b" ? 100 : 150)) } }
        use = FolderUse(saved: use.saved)
        use.visit("/new", at: ago(days: 0.01))
        let best = use.best(3, at: now) { _ in true }
        #expect(best.count == 3 && best.contains("/new") && best.last == "/new")
        #expect(use.best(3, at: now) { $0 != "/new" }.count == 3)
        #expect(use.best(0, at: now) { _ in true }.isEmpty)
    }

    @Test func oldHabitsFade() {
        var use = FolderUse()
        for second in 0..<20 { use.visit(second % 2 == 0 ? "/old" : "/x", at: ago(days: 60).addingTimeInterval(Double(second) * 60)) }
        use.visit("/fresh", at: ago(days: 1))
        #expect(use.points("/old", at: now) < use.points("/fresh", at: now))
    }

    @Test func foldersOnTheWayDontCount() {
        var use = FolderUse()
        use.visit("/a", at: now)
        use.visit("/a/b", at: now.addingTimeInterval(1))
        use.visit("/a/b/c", at: now.addingTimeInterval(2))
        #expect(Set(use.records.keys) == ["/a/b/c"])
        use.visit("/a/b/c/d", at: now.addingTimeInterval(20))
        #expect(Set(use.records.keys) == ["/a/b/c", "/a/b/c/d"], "someone who stayed was really there")
        use.visit("/ab", at: now.addingTimeInterval(20.5))
        #expect(use.records.count == 3)
        use.forget("/ab")
        #expect(use.records["/ab"] == nil && FolderUse(saved: use.saved) == use)
    }

    @Test func ordersKeepThingsThatComeAndGo() {
        let usual = ["airdrop", "home", "mac", "stick", "trash"]
        #expect(Order.merge([], with: usual) == usual)
        #expect(Order.merge(["trash", "home", "mac", "airdrop"], with: usual) == ["trash", "home", "mac", "stick", "airdrop"])
        // The stick is away while something moves, and is still behind the Mac later.
        #expect(Order.merge(["mac", "airdrop", "home", "trash"], with: usual) == ["mac", "stick", "airdrop", "home", "trash"])
        #expect(Order.move("trash", before: "airdrop", in: usual).first == "trash")
        #expect(Order.move("airdrop", before: nil, in: usual).last == "airdrop")
        #expect(Order.move("home", before: "home", in: usual) == usual)
    }
}
