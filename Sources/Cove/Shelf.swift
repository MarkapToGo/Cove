import AppKit
import CoveCore

/// Files put aside to be copied or moved together. They stay where they are until then.
final class Shelf {
    static let shared = Shelf()
    static let changed = Notification.Name("CoveShelfChanged")

    private(set) var files: [URL] = [] { didSet { if files != oldValue { NotificationCenter.default.post(name: Self.changed, object: nil) } } }

    private init() {
        NotificationCenter.default.addObserver(self, selector: #selector(prune), name: FileChanges.didFinish, object: nil)
    }

    func add(_ urls: [URL]) {
        let present = Set(files.map(\.path))
        files += urls.filter { !present.contains($0.path) }
    }

    func remove(_ urls: [URL]) { files.removeAll { urls.contains($0) } }
    func clear() { files = [] }

    /// Another app may have moved the files. Cove hears nothing about that, so look again.
    func pruneSoon(after operation: NSDragOperation) {
        if !operation.isEmpty { Task { try? await Task.sleep(for: .seconds(1)); prune() } }
    }

    /// Files that were moved or deleted leave the shelf.
    @objc func prune() {
        let files = files
        guard !files.isEmpty else { return }
        Task {
            let gone = await Background.run { files.filter { !FileManager.default.fileExists(atPath: $0.path) } }
            if !gone.isEmpty { remove(gone) }
        }
    }
}

/// The shelf at the bottom of the sidebar, always in reach: just an icon with a number.
/// It shows its name under the pointer, and opens up into a field when files are dragged onto it.
/// A click lists the files. Dragging the icon takes all of them along.
final class ShelfViewController: NSViewController {
    var onTransfer: ((_ files: [URL], _ moving: Bool) -> Void)?

    private let tray = ShelfTray()
    let popover = NSPopover()

    override func loadView() {
        view = tray
        tray.onClick = { [weak self] in self?.open() }
        let list = ShelfListController()
        list.onTransfer = { [weak self] files, moving in
            self?.popover.close()
            self?.onTransfer?(files, moving)
        }
        popover.contentViewController = list
        popover.behavior = .transient
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: Shelf.changed, object: nil)
        refresh()
    }

    @objc private func refresh() { tray.count = Shelf.shared.files.count }

    /// Switched off in the settings, it takes no space at all.
    var isOn = true {
        didSet {
            guard isOn != oldValue else { return }
            if !isOn { popover.close() }
            view.isHidden = !isOn
            tray.isFolded = !isOn
        }
    }

    func open() {
        guard isOn, view.window != nil else { return }
        if popover.isShown { popover.close() } else { popover.show(relativeTo: tray.icon.bounds, of: tray.icon, preferredEdge: .maxY) }
    }
}

/// The icon, and the field for dropping files.
final class ShelfTray: NSView, NSDraggingSource {
    static let low: CGFloat = 36, high: CGFloat = 84
    var onClick: (() -> Void)?
    let icon = NSImageView()
    let label = NSTextField(labelWithString: "")
    private let number = NSTextField(labelWithString: "")
    private var height: NSLayoutConstraint!
    private var pressed: NSEvent?

    var count = 0 { didSet { update() } }
    private(set) var isHovered = false { didSet { update() } }
    /// Files are held over the shelf.
    private(set) var isOpen = false {
        didSet {
            guard isOpen != oldValue else { return }
            updateHeight()
            update()
            needsDisplay = true
        }
    }

    var isFolded = false { didSet { updateHeight() } }
    private func updateHeight() { height.constant = isFolded ? 0 : isOpen ? Self.high : Self.low }

    init() {
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])
        icon.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        number.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingTail
        label.textColor = .secondaryLabelColor
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for part in [icon, number, label] as [NSView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            addSubview(part)
            part.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        height = heightAnchor.constraint(equalToConstant: Self.low)
        NSLayoutConstraint.activate([
            height, icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18), icon.widthAnchor.constraint(equalToConstant: 22),
            number.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),
            label.leadingAnchor.constraint(equalTo: number.trailingAnchor, constant: 4),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func update() {
        icon.image = NSImage(systemSymbolName: count > 0 ? "tray.full" : "tray", accessibilityDescription: nil)
        icon.contentTintColor = isOpen || isHovered ? .labelColor : .secondaryLabelColor
        number.stringValue = count > 0 ? "\(count)" : ""
        label.stringValue = isOpen ? text("Drop Here") : text("Shelf")
        label.isHidden = !isOpen && !isHovered
        setAccessibilityLabel(text("Shelf"))
        setAccessibilityValue(count)
    }

    override func draw(_ dirty: NSRect) {
        guard isOpen else { return }
        let field = NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: 8), xRadius: 8, yRadius: 8)
        NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
        field.fill()
        NSColor.controlAccentColor.setStroke()
        field.lineWidth = 1.5
        field.setLineDash([5, 4], count: 2, phase: 0)
        field.stroke()
    }

    // MARK: Pointer

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) { pressed = event }
    override func mouseUp(with event: NSEvent) {
        if pressed != nil { onClick?() }
        pressed = nil
    }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }

    override func mouseDragged(with event: NSEvent) {
        guard let start = pressed, hypot(event.locationInWindow.x - start.locationInWindow.x, event.locationInWindow.y - start.locationInWindow.y) > 4 else { return }
        pressed = nil
        let files = Shelf.shared.files, place = convert(start.locationInWindow, from: nil)
        guard !files.isEmpty else { return }
        beginDraggingSession(with: files.map { url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            item.setDraggingFrame(NSRect(x: place.x - 16, y: place.y - 16, width: 32, height: 32), contents: NSWorkspace.shared.icon(forFile: url.path))
            return item
        }, event: start, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { [.copy, .move, .generic] }
    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) { Shelf.shared.pruneSoon(after: operation) }

    // MARK: Dropping

    override func draggingEntered(_ info: any NSDraggingInfo) -> NSDragOperation {
        // Its own files are already here.
        isOpen = info.draggingPasteboard.hasFiles && info.draggingSource as? NSView !== self
        return isOpen ? .generic : []
    }
    override func draggingUpdated(_ info: any NSDraggingInfo) -> NSDragOperation { isOpen ? .generic : [] }
    override func draggingExited(_ info: (any NSDraggingInfo)?) { isOpen = false }
    override func draggingEnded(_ info: any NSDraggingInfo) { isOpen = false }
    override func performDragOperation(_ info: any NSDraggingInfo) -> Bool {
        let files = info.draggingPasteboard.files
        Shelf.shared.add(files)
        return !files.isEmpty
    }
}

/// The collected files, shown when the shelf is clicked.
final class ShelfListController: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegate {
    var onTransfer: ((_ files: [URL], _ moving: Bool) -> Void)?

    private static let rowHeight: CGFloat = 26, mostRows = 8
    private let icons = NSCollectionView()
    private let scroll = NSScrollView()
    private let hint = NSTextField(wrappingLabelWithString: text("Drag files here to collect them"))
    private let clearButton = NSButton(title: text("Clear"), target: nil, action: nil)
    private let actions = NSStackView()
    private var listHeight: NSLayoutConstraint!

    override func loadView() {
        view = NSView()
        view.widthAnchor.constraint(equalToConstant: 250).isActive = true
        let row = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(Self.rowHeight))
        icons.collectionViewLayout = NSCollectionViewCompositionalLayout(
            section: NSCollectionLayoutSection(group: .horizontal(layoutSize: row, subitems: [NSCollectionLayoutItem(layoutSize: row)]))
        )
        icons.isSelectable = true
        icons.allowsMultipleSelection = true
        icons.backgroundColors = [.clear]
        icons.dataSource = self
        icons.delegate = self
        icons.register(ShelfItem.self, forItemWithIdentifier: ShelfItem.id)
        icons.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        icons.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: false)
        icons.setAccessibilityLabel(text("Shelf"))
        scroll.documentView = icons
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        // Same look as the headings of the sidebar.
        let title = NSTextField(labelWithString: text("Shelf"))
        title.font = .systemFont(ofSize: 11, weight: .semibold)
        title.textColor = .tertiaryLabelColor
        clearButton.target = self
        clearButton.action = #selector(clear(_:))
        clearButton.isBordered = false
        clearButton.font = .systemFont(ofSize: 11)
        clearButton.contentTintColor = .secondaryLabelColor
        let top = NSStackView(views: [title, NSView(), clearButton])

        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.alignment = .center
        for (name, action) in [("Copy Here", #selector(copyHere(_:))), ("Move Here", #selector(moveHere(_:)))] {
            let button = NSButton(title: text(name), target: self, action: action)
            button.controlSize = .small
            actions.addArrangedSubview(button)
            button.widthAnchor.constraint(equalTo: actions.widthAnchor).isActive = true
        }
        actions.orientation = .vertical
        actions.spacing = 4

        let stack = NSStackView(views: [top, hint, scroll, actions])
        stack.orientation = .vertical
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 10, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        listHeight = scroll.heightAnchor.constraint(equalToConstant: Self.rowHeight)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor), stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.topAnchor), stack.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            listHeight,
        ] + [top, hint, scroll, actions].map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -20) })
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: Shelf.changed, object: nil)
        refresh()
    }

    @objc private func refresh() {
        let count = Shelf.shared.files.count
        icons.reloadData()
        hint.isHidden = count > 0
        for part in [scroll, actions, clearButton] as [NSView] { part.isHidden = count == 0 }
        listHeight.constant = Self.rowHeight * CGFloat(min(max(count, 1), Self.mostRows))
    }

    @objc private func copyHere(_ sender: Any?) { onTransfer?(Shelf.shared.files, false) }
    @objc private func moveHere(_ sender: Any?) { onTransfer?(Shelf.shared.files, true) }
    @objc private func clear(_ sender: Any?) { Shelf.shared.clear() }

    func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { Shelf.shared.files.count }

    func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let item = view.makeItem(withIdentifier: ShelfItem.id, for: path)
        (item as? ShelfItem)?.show(Shelf.shared.files[path.item])
        return item
    }

    func collectionView(_ view: NSCollectionView, pasteboardWriterForItemAt path: IndexPath) -> (any NSPasteboardWriting)? { Shelf.shared.files[path.item] as NSURL }

    func collectionView(_ view: NSCollectionView, draggingSession session: NSDraggingSession, endedAt point: NSPoint, dragOperation operation: NSDragOperation) {
        Shelf.shared.pruneSoon(after: operation)
    }

    private final class ShelfItem: NSCollectionViewItem {
        static let id = NSUserInterfaceItemIdentifier("shelf")

        override func loadView() {
            view = NSView()
            view.wantsLayer = true
            view.layer?.cornerRadius = 6
            let icon = NSImageView(), name = NSTextField(labelWithString: "")
            icon.imageScaling = .scaleProportionallyUpOrDown
            name.font = .systemFont(ofSize: 12)
            name.lineBreakMode = .byTruncatingMiddle
            for part in [icon, name] as [NSView] {
                part.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(part)
            }
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4), icon.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 20), icon.heightAnchor.constraint(equalToConstant: 20),
                name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6), name.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
                name.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            ])
            imageView = icon
            textField = name
        }

        private var shown: URL?
        private var preview: ThumbnailStore.Request?

        override var isSelected: Bool { didSet { view.layer?.backgroundColor = isSelected ? NSColor.selectedContentBackgroundColor.cgColor : nil } }

        func show(_ url: URL) {
            textField?.stringValue = url.lastPathComponent
            view.toolTip = url.path
            imageView?.image = NSWorkspace.shared.icon(forFile: url.path)
            preview?.cancel()
            preview = nil
            shown = url
            Task { [weak self] in
                guard let item = await Background.run({ DirectoryReader.item(at: url) }), let self, shown == url else { return }
                preview = ThumbnailStore.shared.request(for: item, side: 20, scale: view.window?.backingScaleFactor ?? 2) { [weak self] image in
                    if self?.shown == url { self?.imageView?.image = image }
                }
            }
        }
    }
}
