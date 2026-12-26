import AppKit
import Testing
@testable import Cove

@MainActor struct FinderClicksTests {
    private let screen = NSRect(x: -100, y: 50, width: 2000, height: 1200)

    @Test func onlyTheFirstIconIsFinder() {
        let dock = NSRect(x: 500, y: 54, width: 800, height: 90)
        func isFinder(_ x: CGFloat, _ y: CGFloat = 100) -> Bool { DockSide.bottom.isFirstIcon(at: NSPoint(x: x, y: y), on: screen, isDock: dock.contains) }
        #expect(isFinder(545) && isFinder(515) && isFinder(575))
        #expect(!isFinder(630), "the second icon")
        #expect(!isFinder(1260), "the Trash")
        #expect(!isFinder(300) && !isFinder(545, 400), "beside the Dock")
    }

    @Test func finderIsAtTheTopOfAnUprightDock() {
        let dock = NSRect(x: -96, y: 300, width: 90, height: 700)
        func isFinder(_ y: CGFloat) -> Bool { DockSide.left.isFirstIcon(at: NSPoint(x: -50, y: y), on: screen, isDock: dock.contains) }
        #expect(isFinder(955))
        #expect(!isFinder(870) && !isFinder(340))
    }

    @Test func anUnknownShapeLeavesTheClickToFinder() {
        #expect(!DockSide.bottom.isFirstIcon(at: NSPoint(x: -80, y: 60), on: screen) { _ in true })
    }

    @Test func offByDefault() { #expect(!UserDefaults().bool(forKey: Settings.finderClicks)) }
}
