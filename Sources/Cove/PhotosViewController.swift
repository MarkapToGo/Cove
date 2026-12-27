import AppKit
import CoveCore

/// The photo library inside a Cove window: albums, a grid by month, and a large view for a single photo.
final class PhotosViewController: NSViewController, Cover, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout, NSFilePromiseProviderDelegate, NSMenuItemValidation {
    struct Month { let title: String; let photos: [Photo] }

    var coverTitle: String { text("Photo Library") }
    var place: SidebarViewController.Kind { .photos }

    let source: any PhotoSource
    private(set) var months: [Month] = []
    private var albums: [Album] = []
    private var album = Album(id: "all", title: "", kind: .all)
    private var loading: Task<Void, Never>?

    let grid = PhotoGrid()
    private let scroll = NSScrollView()
    let viewer: PhotoViewer
    private let albumButton = NSPopUpButton()
    private let count = NSTextField(labelWithString: "")
    private let size = NSSlider(value: 150, minValue: 90, maxValue: 320, target: nil, action: nil)
    private let message = NSTextField(wrappingLabelWithString: "")
    private let allowButton = NSButton(title: text("Open System Settings"), target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private static let sizeKey = "PhotoSize"
    /// How many photos the album has, and how many copies are waiting for their originals.
    private var total: Int? { didSet { showCount() } }
    private var copies = 0 { didSet { showCount() } }
    private func showCount() { count.stringValue = copies > 0 ? text("Getting the originals …") : total.map { $0 == 1 ? text("1 item") : text("%lld items", Int64($0)) } ?? "" }

    init(_ source: any PhotoSource) {
        self.source = source
        viewer = PhotoViewer(source)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let back = NSVisualEffectView()
        back.material = .contentBackground
        view = back

        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 3
        layout.minimumLineSpacing = 3
        layout.sectionInset = NSEdgeInsets(top: 0, left: 14, bottom: 14, right: 14)
        layout.sectionHeadersPinToVisibleBounds = true
        grid.collectionViewLayout = layout
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.backgroundColors = [.clear]
        grid.dataSource = self
        grid.delegate = self
        grid.register(PhotoItem.self, forItemWithIdentifier: PhotoItem.id)
        grid.register(MonthHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: MonthHeader.id)
        grid.setDraggingSourceOperationMask(.copy, forLocal: true)
        grid.setDraggingSourceOperationMask(.copy, forLocal: false)
        grid.onOpen = { [weak self] in self?.open($0) }
        grid.setAccessibilityLabel(text("Photos"))
        let menu = NSMenu()
        for (title, action) in [("Open", #selector(openSelected(_:))), ("Copy", #selector(copy(_:))), ("Save a Copy…", #selector(saveCopy(_:)))] {
            let item = menu.addItem(withTitle: text(title), action: action, keyEquivalent: "")
            item.target = self
            item.showIcon(for: title)
        }
        grid.menu = menu

        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let saved = UserDefaults.standard.double(forKey: Self.sizeKey)
        if saved > 0 { size.doubleValue = saved }
        size.controlSize = .small
        size.target = self
        size.action = #selector(sizeChanged(_:))
        size.setAccessibilityLabel(text("Size"))
        size.widthAnchor.constraint(equalToConstant: 110).isActive = true
        albumButton.target = self
        albumButton.action = #selector(albumChosen(_:))
        albumButton.isBordered = false
        albumButton.font = .systemFont(ofSize: 14, weight: .semibold)
        count.font = .systemFont(ofSize: 11)
        count.textColor = .secondaryLabelColor
        message.alignment = .center
        message.textColor = .secondaryLabelColor
        message.isHidden = true
        allowButton.isHidden = true
        allowButton.target = self
        allowButton.action = #selector(openPrivacy(_:))
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let bar = NSStackView(views: [albumButton, count, gap, size])
        bar.spacing = 8
        addChild(viewer)
        viewer.view.isHidden = true
        viewer.onClose = { [weak self] in self?.closeViewer() }
        viewer.onMove = { [weak self] in self?.show(step: $0) }
        viewer.onCopy = { [weak self] in self?.copy(nil) }
        viewer.onSave = { [weak self] in self?.saveCopy(nil) }
        for part in [bar, scroll, message, allowButton, spinner, viewer.view] as [NSView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        let top = view.safeAreaLayoutGuide.topAnchor
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: top, constant: 6), bar.heightAnchor.constraint(equalToConstant: 28),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14), bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 6), scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            message.centerXAnchor.constraint(equalTo: view.centerXAnchor), message.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
            allowButton.topAnchor.constraint(equalTo: message.bottomAnchor, constant: 12), allowButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor), spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            viewer.view.topAnchor.constraint(equalTo: view.topAnchor), viewer.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            viewer.view.leadingAnchor.constraint(equalTo: view.leadingAnchor), viewer.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        source.onChange = { [weak self] in self?.reloadSoon() }
        NotificationCenter.default.addObserver(self, selector: #selector(tryAgain), name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // Rows always fill the width, so the photos are a little larger or smaller than the slider says.
        guard let layout = grid.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        // Room for the scroll bar is always kept, whether it is there yet or not.
        let bar = scroll.scrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        let width = scroll.frame.width - 28 - bar
        guard width > 50 else { return }
        let columns = max(1, ((width + 3) / (size.doubleValue + 3)).rounded())
        let side = ((width + 3) / columns - 3).rounded(.down)
        if layout.itemSize.width != side { layout.itemSize = NSSize(width: side, height: side); layout.invalidateLayout() }
    }

    // MARK: Loading

    /// Called whenever the library comes on screen.
    func load() {
        loading?.cancel()
        if months.isEmpty { spinner.startAnimation(nil) }
        loading = Task {
            guard await source.allow() else {
                spinner.stopAnimation(nil)
                message.stringValue = text("Cove may not see your photos yet. Allow it under Privacy & Security, Photos.")
                message.isHidden = false
                allowButton.isHidden = false
                return
            }
            allowButton.isHidden = true
            albums = await source.albums()
            showAlbums()
            let photos = await source.photos(in: album)
            guard !Task.isCancelled else { return }
            let months = await Background.run { Self.byMonth(photos) }
            guard !Task.isCancelled else { return }
            spinner.stopAnimation(nil)
            let selected = Set(selectedPhotos.map(\.id))
            self.months = months
            grid.reloadData()
            grid.selectionIndexPaths = Set(paths { selected.contains($0.id) })
            total = photos.count
            message.stringValue = text("There are no photos here.")
            message.isHidden = !photos.isEmpty
        }
    }

    private func reloadSoon() {
        guard view.window != nil, !view.isHiddenOrHasHiddenAncestor else { return }
        loading?.cancel()
        loading = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { load() }
        }
    }

    @objc private func tryAgain() { if isViewLoaded, !allowButton.isHidden { load() } }
    @objc private func openPrivacy(_ sender: Any?) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") { NSWorkspace.shared.open(url) }
    }

    nonisolated static func byMonth(_ photos: [Photo]) -> [Month] {
        let calendar = Calendar.current, format = DateFormatter()
        format.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        var months: [Month] = [], current: [Photo] = [], span: DateInterval?
        func finish() {
            if !current.isEmpty { months.append(Month(title: span.map { format.string(from: $0.start) } ?? "", photos: current)) }
            current = []
        }
        // Sorted by date, so a new month starts only where one ends.
        for photo in photos {
            let fits = photo.date.map { date in span.map { date >= $0.start && date < $0.end } ?? false } ?? (span == nil && !current.isEmpty)
            if !fits {
                finish()
                span = photo.date.flatMap { calendar.dateInterval(of: .month, for: $0) }
            }
            current.append(photo)
        }
        finish()
        return months
    }

    private func showAlbums() {
        albumButton.removeAllItems()
        for (index, album) in albums.enumerated() {
            if index > 0, album.kind == .own, albums[index - 1].kind != .own { albumButton.menu?.addItem(.separator()) }
            let item = NSMenuItem(title: album.title, action: nil, keyEquivalent: "")
            item.representedObject = album.id
            albumButton.menu?.addItem(item)
        }
        albumButton.selectItem(at: albumButton.indexOfItem(withRepresentedObject: album.id))
    }

    @objc private func albumChosen(_ sender: Any?) {
        guard let id = albumButton.selectedItem?.representedObject as? String, let chosen = albums.first(where: { $0.id == id }) else { return }
        choose(chosen)
    }

    func choose(_ chosen: Album) {
        album = chosen
        grid.deselectAll(nil)
        grid.scroll(.zero)
        load()
    }

    @objc private func sizeChanged(_ sender: Any?) {
        UserDefaults.standard.set(size.doubleValue, forKey: Self.sizeKey)
        view.needsLayout = true
    }

    // MARK: Grid

    func numberOfSections(in view: NSCollectionView) -> Int { months.count }
    func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { months[section].photos.count }

    func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let item = view.makeItem(withIdentifier: PhotoItem.id, for: path)
        let side = (view.collectionViewLayout as? NSCollectionViewFlowLayout)?.itemSize.width ?? 150
        (item as? PhotoItem)?.show(months[path.section].photos[path.item], from: source, side: side * (view.window?.backingScaleFactor ?? 2))
        return item
    }

    func collectionView(_ view: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind, at path: IndexPath) -> NSView {
        let header = view.makeSupplementaryView(ofKind: kind, withIdentifier: MonthHeader.id, for: path)
        (header as? MonthHeader)?.label.stringValue = months[path.section].title
        return header
    }

    func collectionView(_ view: NSCollectionView, layout: NSCollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> NSSize { NSSize(width: 10, height: 34) }

    private func paths(_ matches: (Photo) -> Bool) -> [IndexPath] {
        months.enumerated().flatMap { section, month in month.photos.indices.filter { matches(month.photos[$0]) }.map { IndexPath(item: $0, section: section) } }
    }

    private func photo(_ path: IndexPath) -> Photo? {
        months.indices.contains(path.section) && months[path.section].photos.indices.contains(path.item) ? months[path.section].photos[path.item] : nil
    }

    var selectedPhotos: [Photo] { grid.selectionIndexPaths.sorted().compactMap(photo) }

    // MARK: One photo

    @objc private func openSelected(_ sender: Any?) { if let first = grid.selectionIndexPaths.min() { open(first) } }

    func open(_ path: IndexPath) {
        guard let photo = photo(path) else { return }
        grid.selectionIndexPaths = [path]
        viewer.view.isHidden = false
        viewer.show(photo)
        view.window?.makeFirstResponder(viewer.stage)
    }

    private func closeViewer() {
        viewer.stop()
        viewer.view.isHidden = true
        view.window?.makeFirstResponder(grid)
    }

    private func show(step: Int) {
        guard let path = grid.selectionIndexPaths.first else { return }
        var item = path.item + step, section = path.section
        if item < 0 {
            section -= 1
            guard section >= 0 else { return }
            item = months[section].photos.count - 1
        } else if item >= months[section].photos.count {
            section += 1
            item = 0
            guard section < months.count else { return }
        }
        let next = IndexPath(item: item, section: section)
        grid.selectionIndexPaths = [next]
        grid.scrollToItems(at: [next], scrollPosition: .nearestHorizontalEdge)
        viewer.show(months[section].photos[item])
    }

    /// Leaves the large view first. False if there was nothing to leave.
    func goBack() -> Bool {
        guard !viewer.view.isHidden else { return false }
        closeViewer()
        return true
    }

    /// The library leaves the screen.
    func stop() {
        viewer.stop()
        viewer.view.isHidden = true
    }

    // MARK: Copies

    func validateMenuItem(_ item: NSMenuItem) -> Bool { !selectedPhotos.isEmpty }

    /// The original files, ready to be pasted into any folder.
    @objc func copy(_ sender: Any?) {
        withOriginals { files, _ in NSPasteboard.forFiles.write(files: files) }
    }

    @objc private func saveCopy(_ sender: Any?) {
        guard let window = view.window else { return }
        Task { if let folder = await FolderChooser.choose(title: text("Save a Copy"), button: text("Save Here"), over: window).first { save(to: folder) } }
    }

    func save(to folder: URL) {
        withOriginals { files, window in _ = await FileChanges.shared.transfer(files, to: folder, move: false, window: window) }
    }

    /// Photos that are only in iCloud are downloaded first.
    private func withOriginals(_ use: @escaping ([URL], NSWindow?) async -> Void) {
        let photos = selectedPhotos, window = view.window
        guard !photos.isEmpty else { NSSound.beep(); return }
        copies += 1
        Task {
            do { await use(try await source.originals(of: photos), window) } catch {
                let alert = NSAlert()
                alert.messageText = text("The originals could not be copied.")
                alert.informativeText = error.localizedDescription
                if let window { await alert.beginSheetModal(for: window) }
            }
            copies -= 1
        }
    }

    // MARK: Dragging out

    func collectionView(_ view: NSCollectionView, pasteboardWriterForItemAt path: IndexPath) -> (any NSPasteboardWriting)? {
        guard let photo = photo(path) else { return nil }
        let promise = NSFilePromiseProvider(fileType: photo.isVideo ? "public.movie" : "public.image", delegate: self)
        promise.userInfo = photo.id
        return promise
    }

    func filePromiseProvider(_ promise: NSFilePromiseProvider, fileNameForType type: String) -> String {
        paths { $0.id == promise.userInfo as? String }.first.flatMap(photo).map(source.fileName) ?? "Photo"
    }

    func filePromiseProvider(_ promise: NSFilePromiseProvider, writePromiseTo url: URL) async throws {
        guard let photo = paths({ $0.id == promise.userInfo as? String }).first.flatMap(photo) else { throw CocoaError(.fileNoSuchFile) }
        try await source.write(photo, to: url)
    }
}

/// The grid opens photos with a double-click, Return or the space bar.
final class PhotoGrid: NSCollectionView {
    var onOpen: ((IndexPath) -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) { onOpen?(path); return }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if [36, 49, 76].contains(event.keyCode), let path = selectionIndexPaths.min() { onOpen?(path) } else { super.keyDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return nil }
        if !selectionIndexPaths.contains(path) { selectionIndexPaths = [path] }
        return menu
    }
}

private final class MonthHeader: NSView, NSCollectionViewElement {
    static let id = NSUserInterfaceItemIdentifier("month")
    let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.id
        let back = NSVisualEffectView()
        back.material = .headerView
        back.blendingMode = .withinWindow
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        for part in [back, label] as [NSView] { part.translatesAutoresizingMaskIntoConstraints = false; addSubview(part) }
        NSLayoutConstraint.activate([
            back.topAnchor.constraint(equalTo: topAnchor), back.bottomAnchor.constraint(equalTo: bottomAnchor),
            back.leadingAnchor.constraint(equalTo: leadingAnchor), back.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }
}

final class PhotoItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("photo")
    private let picture = NSView(), badge = NSTextField(labelWithString: ""), heart = NSImageView()
    private var cancel: (() -> Void)?
    private var photo: Photo?

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        picture.wantsLayer = true
        picture.layer?.contentsGravity = .resizeAspectFill
        picture.layer?.masksToBounds = true
        picture.layer?.cornerRadius = 4
        picture.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        badge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        badge.textColor = .white
        heart.image = NSImage(systemSymbolName: "heart.fill", accessibilityDescription: text("Favorite"))
        heart.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        heart.contentTintColor = .white
        for part in [picture, badge, heart] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        for part in [badge, heart] {
            part.wantsLayer = true
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.7)
            shadow.shadowBlurRadius = 3
            part.shadow = shadow
        }
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: view.topAnchor), picture.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            picture.leadingAnchor.constraint(equalTo: view.leadingAnchor), picture.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            badge.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6), badge.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -5),
            heart.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6), heart.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -5),
        ])
    }

    func show(_ photo: Photo, from source: any PhotoSource, side: CGFloat) {
        cancel?()
        self.photo = photo
        badge.stringValue = photo.isVideo ? Duration.seconds(photo.seconds.rounded()).formatted(.time(pattern: .minuteSecond)) : ""
        heart.isHidden = !photo.isFavorite
        picture.layer?.contents = nil
        view.setAccessibilityLabel((photo.isVideo ? text("Video") : text("Photo")) + (photo.date.map { ", " + $0.formatted(date: .long, time: .shortened) } ?? ""))
        cancel = source.picture(of: photo, side: side, fills: true) { [weak self] image in
            if self?.photo == photo { self?.picture.layer?.contents = image }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancel?()
        cancel = nil
        photo = nil
        picture.layer?.contents = nil
    }

    override var isSelected: Bool { didSet { mark() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { mark() } }

    private func mark() {
        let isMarked = isSelected && highlightState != .forDeselection || highlightState == .forSelection
        picture.layer?.borderWidth = isMarked ? 3 : 0
        picture.layer?.borderColor = NSColor.controlAccentColor.cgColor
    }
}
