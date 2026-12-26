import AppKit
import CoveCore

extension Tag {
    /// Finder's seven colors, with the names the user knows from there.
    static var standard: [Tag] {
        let names = NSWorkspace.shared.fileLabels
        return colors.map { Tag(names.indices.contains($0.rawValue) ? names[$0.rawValue] : "\($0)", $0) }
    }
}

extension Tag.Color {
    var paint: NSColor {
        switch self {
        case .none: .tertiaryLabelColor
        case .gray: .systemGray
        case .green: .systemGreen
        case .purple: .systemPurple
        case .blue: .systemBlue
        case .yellow: .systemYellow
        case .red: .systemRed
        case .orange: .systemOrange
        }
    }

    /// A dot for menus.
    var dot: NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { [paint] area in
            paint.setFill()
            NSBezierPath(ovalIn: area.insetBy(dx: 1.5, dy: 1.5)).fill()
            return true
        }
    }
}

/// The dots beside a file's name. Up to three, the last one in front, as in Finder.
final class TagDots: NSView {
    var tags: [Tag] = [] {
        didSet {
            guard tags != oldValue else { return }
            isHidden = tags.isEmpty
            toolTip = tags.map(\.name).joined(separator: ", ")
            setAccessibilityLabel(toolTip)
            needsDisplay = true
            superview?.needsLayout = true
        }
    }
    static let height: CGFloat = 11
    var width: CGFloat { tags.isEmpty ? 0 : Self.height + CGFloat(min(tags.count, 3) - 1) * 5 }

    override func draw(_ dirtyRect: NSRect) {
        for (index, tag) in tags.suffix(3).enumerated() {
            let circle = NSBezierPath(ovalIn: NSRect(x: CGFloat(index) * 5 + 1, y: 1, width: Self.height - 2, height: Self.height - 2))
            if tag.color == .none { NSColor.textBackgroundColor.setFill() } else { tag.color.paint.setFill() }
            circle.fill()
            (tag.color == .none ? NSColor.secondaryLabelColor : .textBackgroundColor).setStroke()
            circle.lineWidth = 1
            circle.stroke()
        }
    }
}

/// The row of colored dots in the right-click menu.
final class TagRow: NSView {
    private let onChoose: (Tag) -> Void

    init(marked: Set<Tag>, onChoose: @escaping (Tag) -> Void) {
        self.onChoose = onChoose
        super.init(frame: NSRect(x: 0, y: 0, width: 22 + 7 * 24, height: 28))
        for (index, tag) in Tag.standard.enumerated() {
            let dot = Dot(tag, isOn: marked.contains(tag))
            dot.frame = NSRect(x: 18 + CGFloat(index) * 24, y: 3, width: 22, height: 22)
            dot.target = self
            dot.action = #selector(chosen(_:))
            addSubview(dot)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func chosen(_ sender: Dot) {
        enclosingMenuItem?.menu?.cancelTracking()
        onChoose(sender.dot)
    }

    private final class Dot: NSButton {
        let dot: Tag
        private var isUnderMouse = false { didSet { needsDisplay = true } }

        init(_ tag: Tag, isOn: Bool) {
            dot = tag
            super.init(frame: .zero)
            setButtonType(.toggle)
            isBordered = false
            title = ""
            state = isOn ? .on : .off
            toolTip = tag.name
            setAccessibilityLabel(tag.name)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func mouseEntered(with event: NSEvent) { isUnderMouse = true }
        override func mouseExited(with event: NSEvent) { isUnderMouse = false }

        override func draw(_ dirtyRect: NSRect) {
            let area = bounds.insetBy(dx: isUnderMouse ? 2 : 4, dy: isUnderMouse ? 2 : 4)
            dot.color.paint.setFill()
            NSBezierPath(ovalIn: area).fill()
            guard state == .on else { return }
            let check = NSBezierPath()
            check.move(to: NSPoint(x: area.minX + area.width * 0.27, y: area.midY + (isFlipped ? 0.5 : -0.5)))
            check.line(to: NSPoint(x: area.minX + area.width * 0.44, y: area.midY + (isFlipped ? 1 : -1) * area.height * 0.18))
            check.line(to: NSPoint(x: area.minX + area.width * 0.74, y: area.midY - (isFlipped ? 1 : -1) * area.height * 0.19))
            check.lineWidth = 2
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            NSColor.white.setStroke()
            check.stroke()
        }
    }
}
