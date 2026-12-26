import AppKit

/// The bar above each of two panes. Every pane has its own way back, forward and up, its own view and its own close button.
final class PaneHeader: NSView {
    enum Action { case back, forward, up, icons, list, columns, close }

    static let height: CGFloat = 36
    var onAction: ((Action) -> Void)?
    /// A click anywhere on the bar chooses this pane.
    var onChoose: (() -> Void)?

    private let back = NSButton(), forward = NSButton(), up = NSButton(), close = NSButton()
    private let icon = NSImageView()
    let title = NSTextField(labelWithString: "")
    private let views = NSSegmentedControl()
    private let mark = NSBox()

    init() {
        super.init(frame: .zero)
        for (button, symbol, label) in [(back, "chevron.left", "Back"), (forward, "chevron.right", "Forward"), (up, "chevron.up", "Enclosing Folder"), (close, "xmark", "Close This Pane")] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: text(label))
            button.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
            button.isBordered = false
            button.toolTip = text(label)
            button.target = self
            button.action = #selector(pressed(_:))
            button.widthAnchor.constraint(equalToConstant: 26).isActive = true
            button.heightAnchor.constraint(equalToConstant: 26).isActive = true
        }
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        title.setContentHuggingPriority(.init(1), for: .horizontal)
        icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 16).isActive = true
        views.segmentCount = ViewMode.allCases.count
        for mode in ViewMode.allCases {
            views.setImage(NSImage(systemSymbolName: mode.symbol, accessibilityDescription: mode.title), forSegment: mode.index)
            views.setToolTip(mode.title, forSegment: mode.index)
        }
        views.controlSize = .small
        views.target = self
        views.action = #selector(viewChosen(_:))

        let row = NSStackView(views: [back, forward, up, icon, title, views, close])
        row.spacing = 2
        row.setCustomSpacing(8, after: up)
        row.setCustomSpacing(6, after: icon)
        row.setCustomSpacing(8, after: title)
        row.setCustomSpacing(6, after: views)
        mark.boxType = .custom
        mark.borderWidth = 0
        for part in [row, mark] as [NSView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            addSubview(part)
        }
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1),
            mark.leadingAnchor.constraint(equalTo: leadingAnchor), mark.trailingAnchor.constraint(equalTo: trailingAnchor),
            mark.bottomAnchor.constraint(equalTo: bottomAnchor), mark.heightAnchor.constraint(equalToConstant: 2),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ url: URL, canGoBack: Bool, canGoForward: Bool, canGoUp: Bool, mode: ViewMode, isActive: Bool) {
        title.stringValue = FileManager.default.displayName(atPath: url.path)
        title.textColor = isActive ? .labelColor : .secondaryLabelColor
        icon.image = NSWorkspace.shared.icon(for: .folder)
        icon.alphaValue = isActive ? 1 : 0.6
        back.isEnabled = canGoBack
        forward.isEnabled = canGoForward
        up.isEnabled = canGoUp
        views.selectedSegment = mode.index
        mark.fillColor = isActive ? .controlAccentColor : .separatorColor
        setAccessibilityLabel(title.stringValue)
    }

    override func mouseDown(with event: NSEvent) { onChoose?() }

    @objc private func pressed(_ sender: NSButton) {
        onAction?(sender === back ? .back : sender === forward ? .forward : sender === up ? .up : .close)
    }

    @objc private func viewChosen(_ sender: Any?) { onAction?([.icons, .list, .columns][views.selectedSegment]) }
}
