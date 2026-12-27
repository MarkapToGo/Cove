import AppKit
import CoveCore

/// The numbers beside the lines of a text. A long line that is folded has one number.
final class LineNumbers: NSRulerView {
    private weak var view: NSTextView?
    private(set) var index = LineIndex("")
    private var current = 1

    init(_ view: NSTextView, in scroll: NSScrollView) {
        self.view = view
        super.init(scrollView: scroll, orientation: .verticalRuler)
        clientView = view
        // Otherwise it draws over the text.
        clipsToBounds = true
        reservedThicknessForMarkers = 0
        reservedThicknessForAccessoryView = 0
        scroll.contentView.postsBoundsChangedNotifications = true
        view.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.frameDidChangeNotification, object: view)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    @objc private func moved() { needsDisplay = true }

    private var font: NSFont { .monospacedDigitSystemFont(ofSize: ((view?.font?.pointSize ?? 13) * 0.85).rounded(), weight: .regular) }

    /// After the text, the place in it or its size has changed.
    func show(_ index: LineIndex, current: Int) {
        self.index = index
        self.current = current
        let digits = String(repeating: "0", count: max(2, String(index.count).count)) as NSString
        let width = (digits.size(withAttributes: [.font: font]).width + 20).rounded(.up)
        if ruleThickness != width { ruleThickness = width }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) { drawHashMarksAndLabels(in: dirtyRect) }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        for (number, base) in numbers() {
            let sign = String(number) as NSString, font = font
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: number == current ? NSColor.labelColor : NSColor.tertiaryLabelColor]
            // Without options the place is where the letters stand, so that they are level with the text.
            sign.draw(with: NSRect(x: bounds.width - 10 - sign.size(withAttributes: attributes).width, y: base, width: 0, height: 0), options: [], attributes: attributes)
        }
    }

    /// The lines in sight and where the letters of each stand, from the top of this view.
    func numbers() -> [(number: Int, base: CGFloat)] {
        guard let view, let layout = view.textLayoutManager, let content = layout.textContentManager else { return [] }
        let seen = view.visibleRect, inset = view.textContainerOrigin.y, down = convert(NSPoint.zero, from: view).y + inset
        let top = layout.textLayoutFragment(for: CGPoint(x: 0, y: max(0, seen.minY - inset)))?.rangeInElement.location ?? content.documentRange.location
        var result: [(Int, CGFloat)] = []
        layout.enumerateTextLayoutFragments(from: top, options: [.ensuresLayout, .ensuresExtraLineFragment]) { fragment in
            let frame = fragment.layoutFragmentFrame
            guard frame.minY + inset <= seen.maxY else { return false }
            let number = index.line(at: content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location))
            func base(_ line: NSTextLineFragment) -> CGFloat { down + frame.minY + line.typographicBounds.minY + line.glyphOrigin.y }
            guard let first = fragment.textLineFragments.first else { return true }
            result.append((number, base(first)))
            // The empty line after the last line end belongs to the line before it here.
            if fragment.textLineFragments.count > 1, let last = fragment.textLineFragments.last, last.characterRange.length == 0, number == index.count - 1 { result.append((index.count, base(last))) }
            return true
        }
        return result
    }
}
