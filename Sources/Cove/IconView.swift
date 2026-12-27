import AppKit
import CoveCore

/// A cell whose name can be changed in place.
protocol NameCell: AnyObject {
    var nameField: NSTextField? { get }
    var isEditing: Bool { get set }
}

/// The sizes everything in the icon view is derived from.
struct IconMetrics {
    static let sizes: [CGFloat] = [48, 64, 96, 128, 192]
    static let nameHeight: CGFloat = 32
    let side: CGFloat
    var cell: CGSize { CGSize(width: max(112, side + 32), height: side + 12 + Self.nameHeight + 12) }
}

final class IconLayout: NSCollectionViewLayout {
    var metrics = IconMetrics(side: 64) { didSet { invalidateLayout() } }
    private(set) var grid = IconGrid(count: 0, width: 100, cell: CGSize(width: 100, height: 100))

    override func prepare() {
        guard let collectionView else { return }
        let count = collectionView.numberOfSections > 0 ? collectionView.numberOfItems(inSection: 0) : 0
        grid = IconGrid(count: count, width: collectionView.bounds.width, cell: metrics.cell)
    }

    override var collectionViewContentSize: NSSize {
        NSSize(width: collectionView?.enclosingScrollView?.contentSize.width ?? 0, height: grid.height)
    }

    override func layoutAttributesForItem(at path: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard path.item < grid.count else { return nil }
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: path)
        attributes.frame = grid.frame(path.item)
        return attributes
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        grid.indexes(in: rect).compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
    }

    override func shouldInvalidateLayout(forBoundsChange bounds: NSRect) -> Bool { bounds.width != collectionView?.bounds.width }
}

final class FileCollectionView: NSCollectionView {
    /// Returns true if the key was used.
    var onKey: ((NSEvent) -> Bool)?
    var onDoubleClick: ((Int) -> Void)?
    var onFocus: (() -> Void)?
    /// The item under the last right-click, or nil for the empty space.
    var clickedIndex: Int?

    private func index(at event: NSEvent) -> Int? {
        guard let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)),
              let item = item(at: path) as? IconItem, item.isHit(event) else { return nil }
        return path.item
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let index = index(at: event)
        if event.clickCount == 2, let index { onDoubleClick?(index); return }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        clickedIndex = index(at: event)
        return menu
    }

    override func becomeFirstResponder() -> Bool {
        defer { refreshSelection(); onFocus?() }
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        defer { DispatchQueue.main.async { [weak self] in self?.refreshSelection() } }
        return super.resignFirstResponder()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.removeObserver(self, name: name, object: nil)
            if let window { center.addObserver(self, selector: #selector(refreshSelection), name: name, object: window) }
        }
    }

    /// The selection is blue while the view has the keyboard, gray otherwise.
    var isActive: Bool { window?.isKeyWindow == true && window?.firstResponder === self }

    @objc private func refreshSelection() {
        for case let item as IconItem in visibleItems() { item.refreshColors() }
    }
}

/// One file in the icon view. Laid out by hand, like the list's cells.
final class IconItem: NSCollectionViewItem, NameCell {
    static let id = NSUserInterfaceItemIdentifier("icon")

    private final class Body: NSView {
        weak var owner: IconItem?
        override var isFlipped: Bool { true }
        override func layout() { super.layout(); owner?.arrange() }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); owner?.refreshColors() }
        /// Clicks belong to the collection view, except while a name is being typed.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let hit = super.hitTest(point) else { return nil }
            return owner?.isEditing == true ? hit : self
        }
    }

    private let icon = NSImageView()
    let dots = TagDots()
    /// How it compares with the other pane.
    var mark: FolderCompare.State? {
        didSet {
            guard mark != oldValue else { return }
            if sign.superview == nil { view.addSubview(sign) }
            sign.image = mark?.image
            sign.toolTip = mark?.title
            sign.isHidden = mark == nil
            view.needsLayout = true
        }
    }
    private let sign = NSImageView()
    private let plate = NSView()
    private let namePlate = NSView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private var metrics = IconMetrics(side: 64)
    private var file: FileItem?
    private var fittedName: (name: String, width: CGFloat)?
    private var thumbnail: ThumbnailStore.Request?

    var nameField: NSTextField? { label }

    var isEditing = false {
        didSet {
            if isEditing, let file { label.stringValue = file.name }
            fittedName = nil
            label.isEditable = isEditing
            label.isSelectable = isEditing
            label.drawsBackground = isEditing
            label.backgroundColor = isEditing ? .textBackgroundColor : .clear
            refreshColors()
            arrange()
        }
    }

    override func loadView() {
        let body = Body()
        body.owner = self
        body.wantsLayer = true
        for part in [plate, namePlate] {
            part.wantsLayer = true
            body.addSubview(part)
        }
        plate.layer?.cornerRadius = 8
        namePlate.layer?.cornerRadius = 5
        icon.imageScaling = .scaleProportionallyUpOrDown
        body.addSubview(icon)
        label.font = .systemFont(ofSize: 12)
        label.alignment = .center
        label.maximumNumberOfLines = 2
        label.cell?.truncatesLastVisibleLine = true
        label.isSelectable = false
        body.addSubview(label)
        dots.isHidden = true
        body.addSubview(dots)
        view = body
    }

    func show(_ file: FileItem, metrics: IconMetrics, paleness: CGFloat? = nil, tags: [Tag] = []) {
        dots.tags = tags
        self.file = file
        self.metrics = metrics
        fittedName = nil
        view.toolTip = file.name
        view.setAccessibilityLabel(file.name)
        view.alphaValue = paleness ?? (file.isHidden ? 0.55 : 1)
        thumbnail?.cancel()
        icon.image = IconStore.shared.icon(for: file) { [weak self] image in
            guard let self, self.file == file, thumbnail?.isDone != true else { return }
            icon.image = image
        }
        thumbnail = ThumbnailStore.shared.request(for: file, side: metrics.side, scale: view.window?.backingScaleFactor ?? 2) { [weak self] image in
            if self?.file == file { self?.icon.image = image }
        }
        refreshColors()
        arrange()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbnail?.cancel()
        thumbnail = nil
        file = nil
    }

    override var isSelected: Bool { didSet { refreshColors() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { refreshColors() } }

    func refreshColors() {
        guard isViewLoaded else { return }
        let isTarget = highlightState == .asDropTarget
        let isShown = (isSelected || highlightState == .forSelection || isTarget) && highlightState != .forDeselection
        let isActive = isTarget || (collectionView as? FileCollectionView)?.isActive == true
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            plate.layer?.backgroundColor = isShown ? NSColor.quaternaryLabelColor.cgColor : nil
            let blue: NSColor = isActive ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor
            namePlate.layer?.backgroundColor = isShown && !isEditing ? blue.cgColor : nil
        }
        label.textColor = isShown && isActive && !isEditing ? .alternateSelectedControlTextColor : .labelColor
    }

    fileprivate func arrange() {
        let width = view.bounds.width, side = metrics.side
        let plateFrame = NSRect(x: ((width - side) / 2 - 4).rounded(), y: 2, width: side + 8, height: side + 8)
        plate.frame = plateFrame
        icon.frame = plateFrame.insetBy(dx: 4, dy: 4)
        sign.frame = NSRect(x: plateFrame.maxX - 18, y: plateFrame.maxY - 18, width: 16, height: 16)
        let top = plateFrame.maxY + 3
        if isEditing {
            label.frame = NSRect(x: 2, y: top, width: width - 4, height: IconMetrics.nameHeight + 2)
            return
        }
        let room = NSRect(x: 0, y: 0, width: width - 8 - (dots.tags.isEmpty ? 0 : 2 * (dots.width + 3)), height: IconMetrics.nameHeight)
        if let name = file?.name, fittedName?.name != name || fittedName?.width != room.width {
            label.stringValue = shortened(name, to: room.width)
            fittedName = (name, room.width)
        }
        let size = label.cell?.cellSize(forBounds: room) ?? room.size
        let fitted = NSSize(width: min(ceil(size.width), room.width), height: min(ceil(size.height), room.height))
        label.frame = NSRect(x: ((width - fitted.width) / 2).rounded(), y: top, width: fitted.width, height: fitted.height)
        namePlate.frame = label.frame.insetBy(dx: -2, dy: -1)
        dots.frame = NSRect(x: label.frame.minX - dots.width - 4, y: top + 2, width: dots.width, height: TagDots.height)
    }

    /// Clicks between icons count as clicks on the empty space.
    func isHit(_ event: NSEvent) -> Bool {
        let point = view.convert(event.locationInWindow, from: nil)
        return plate.frame.contains(point) || namePlate.frame.contains(point)
    }

    /// Leaves out the middle of a name that needs more than two lines, so its ending stays visible.
    private func shortened(_ name: String, to width: CGFloat) -> String {
        func fits(_ text: String) -> Bool {
            label.stringValue = text
            let tall = NSRect(x: 0, y: 0, width: width, height: 1000)
            return (label.cell?.cellSize(forBounds: tall).height ?? 0) <= IconMetrics.nameHeight
        }
        // The label must report its full height while measuring.
        label.maximumNumberOfLines = 0
        defer { label.maximumNumberOfLines = 2 }
        if fits(name) { return name }
        let letters = Array(name)
        var low = 2, high = min(letters.count - 1, 200)
        while low < high {
            let kept = (low + high + 1) / 2
            if fits(Self.middleCut(letters, keeping: kept)) { low = kept } else { high = kept - 1 }
        }
        return Self.middleCut(letters, keeping: low)
    }

    private static func middleCut(_ letters: [Character], keeping count: Int) -> String {
        let tail = min(count / 2, 10)
        return String(letters.prefix(count - tail)) + "…" + String(letters.suffix(tail))
    }

    var iconFrameInWindow: NSRect { icon.convert(icon.bounds, to: nil) }
}
