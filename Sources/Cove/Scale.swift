import AppKit
import CoveCore

/// How large the contents of Cove's own windows are. The same for all of them, and kept.
enum Scale {
    static let changed = Notification.Name("CoveScaleChanged"), steps = [50, 60, 75, 90, 100, 110, 125, 150, 175, 200, 250, 300]
    /// Points for letters at 100 %.
    static let normal: CGFloat = 13
    private static let key = "EditorTextSize"

    /// The size of the letters.
    static var size: CGFloat {
        let saved = CGFloat(UserDefaults.standard.double(forKey: key))
        return saved >= normal * 0.5 && saved <= normal * 3 ? saved : normal
    }
    static var factor: CGFloat { size / normal }
    static var percent: Int { Int((factor * 100).rounded()) }
    static var title: String { (Double(percent) / 100).formatted(.percent.precision(.fractionLength(0))) }

    static func set(_ percent: Int) {
        let new = min(max(percent, steps[0]), steps[steps.count - 1])
        guard new != self.percent else { return }
        UserDefaults.standard.set(Double(normal) * Double(new) / 100, forKey: key)
        NotificationCenter.default.post(name: changed, object: nil)
    }
    static func larger() { set(steps.first { $0 > percent } ?? percent) }
    static func smaller() { set(steps.last { $0 < percent } ?? percent) }

    /// Two fingers on the trackpad. Every bit of the way is one step.
    private static var way: CGFloat = 0
    static func pinch(_ event: NSEvent) {
        if event.phase == .began { way = 0 }
        way += event.magnification
        if way > 0.12 { way = 0; larger() } else if way < -0.12 { way = 0; smaller() }
    }
}

/// Minus, the scale, plus. A click on the scale goes back to 100 %.
final class ScaleControl: NSSegmentedControl {
    static let item = NSToolbarItem.Identifier("scale")

    static func make() -> ScaleControl {
        let control = ScaleControl()
        control.segmentCount = 3
        control.trackingMode = .momentary
        control.setImage(NSImage(systemSymbolName: "minus", accessibilityDescription: text("Smaller")), forSegment: 0)
        control.setImage(NSImage(systemSymbolName: "plus", accessibilityDescription: text("Larger")), forSegment: 2)
        control.setWidth(54, forSegment: 1)
        for (index, tip) in [text("Smaller") + " (⌘−)", text("Actual Size") + " (⌘0)", text("Larger") + " (⌘+)"].enumerated() { control.setToolTip(tip, forSegment: index) }
        control.target = control
        control.action = #selector(clicked(_:))
        control.setAccessibilityLabel(text("Scale"))
        NotificationCenter.default.addObserver(control, selector: #selector(show), name: Scale.changed, object: nil)
        control.show()
        return control
    }

    static func toolbarItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: Self.item)
        item.view = make()
        item.label = text("Scale")
        return item
    }

    @objc private func show() {
        setLabel(Scale.title, forSegment: 1)
        setEnabled(Scale.percent > Scale.steps[0], forSegment: 0)
        setEnabled(Scale.percent < Scale.steps[Scale.steps.count - 1], forSegment: 2)
    }
    @objc private func clicked(_ sender: Any?) {
        switch selectedSegment {
        case 0: Scale.smaller()
        case 1: Scale.set(100)
        default: Scale.larger()
        }
    }
}

/// A window whose contents follow the scale: by the control, the menu bar and two fingers.
class ScaledWindowController: NSWindowController, NSMenuItemValidation {
    @objc func largerIcons(_ sender: Any?) { Scale.larger() }
    @objc func smallerIcons(_ sender: Any?) { Scale.smaller() }
    @objc func actualSize(_ sender: Any?) { Scale.set(100) }
    override func magnify(with event: NSEvent) { Scale.pinch(event) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(largerIcons(_:)): item.title = text("Larger"); return Scale.percent < Scale.steps[Scale.steps.count - 1]
        case #selector(smallerIcons(_:)): item.title = text("Smaller"); return Scale.percent > Scale.steps[0]
        case #selector(actualSize(_:)): return Scale.percent != 100
        default: return true
        }
    }
}

extension NSTableView {
    /// Makes rows and columns larger by the same amount and stays at the same place.
    func scale(from old: CGFloat, to new: CGFloat, only: (NSTableColumn) -> Bool = { _ in true }) {
        let ratio = new / old, seen = visibleRect, top = max(0, row(at: NSPoint(x: seen.minX + 1, y: max(seen.minY, 0) + 1)))
        let offset = numberOfRows > 0 ? seen.minY - rect(ofRow: top).minY : 0
        rowHeight = (new * 1.75).rounded()
        for column in tableColumns where only(column) { column.width = (column.width * ratio).rounded(.up) }
        reloadData()
        guard numberOfRows > 0, seen.minY > 0 else { return }
        layoutSubtreeIfNeeded()
        scroll(NSPoint(x: max(0, seen.minX * ratio), y: rect(ofRow: min(top, numberOfRows - 1)).minY + offset * ratio))
    }
}
