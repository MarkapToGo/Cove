import AppKit
import CoveCore
import UniformTypeIdentifiers

/// All archives that are being looked into.
final class ArchiveWindows {
    static let shared = ArchiveWindows()
    private(set) var open: [ArchiveWindowController] = []

    /// Shows what is inside, or brings the window back. "onReveal" gets what was unpacked beside the archive.
    /// An archive inside another one has no such place.
    func show(_ url: URL, beside other: NSWindow?, onReveal: (([URL]) -> Void)?) {
        if let known = open.first(where: { $0.url == url }) { known.loadIfChanged(); known.window?.makeKeyAndOrderFront(nil); return }
        let controller = ArchiveWindowController(url, onReveal: onReveal)
        controller.onClose = { [weak self, weak controller] in self?.open.removeAll { $0 === controller } }
        if let other = open.last?.window ?? other { controller.window?.setFrameTopLeftPoint(NSPoint(x: other.frame.minX + 40, y: other.frame.maxY - 40)) } else { controller.window?.center() }
        open.append(controller)
        controller.window?.makeKeyAndOrderFront(nil)
    }
}

/// The files in an archive as a tree. They can be opened, copied and dragged out one by one. The archive itself never changes.
final class ArchiveWindowController: NSWindowController, NSWindowDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate, NSFilePromiseProviderDelegate, NSMenuItemValidation {
    let url: URL
    var onClose: (() -> Void)?
    private let onReveal: (([URL]) -> Void)?
    let outline = KeyOutlineView()
    let status = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let copyButton = NSButton(), unpackButton = NSButton()
    private(set) var items: [ArchiveItem] = []
    private var isBusy = false { didSet { showState() } }
    private var problem: String?
    private var stamp: TextFile.Stamp?
    /// Everything of one drag is unpacked together, once.
    private var dragged: [ArchiveItem] = []
    private var unpacking: Task<[String: URL], any Error>?

    init(_ url: URL, onReveal: (([URL]) -> Void)?) {
        self.url = url
        self.onReveal = onReveal
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 440), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        super.init(window: window)
        window.title = url.lastPathComponent
        window.representedURL = url
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 420, height: 240)
        window.tabbingMode = .disallowed
        window.delegate = self
        window.contentView = makeContent()
        window.layoutIfNeeded()
        outline.sizeToFit()
        showState()
        load()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func windowWillClose(_ notification: Notification) { onClose?() }

    private func makeContent() -> NSView {
        for (id, title, width) in [("name", "Name", 300), ("size", "Size", 80), ("date", "Date Modified", 170)] as [(String, String, CGFloat)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = text(title)
            column.width = width
            column.minWidth = 60
            if id == "size" { column.headerCell.alignment = .right }
            outline.addTableColumn(column)
        }
        outline.outlineTableColumn = outline.tableColumns[0]
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.style = .inset
        outline.rowHeight = 24
        outline.usesAlternatingRowBackgroundColors = true
        outline.allowsMultipleSelection = true
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(openClicked(_:))
        outline.setDraggingSourceOperationMask(.copy, forLocal: true)
        outline.setDraggingSourceOperationMask(.copy, forLocal: false)
        outline.setAccessibilityLabel(text("Contents of “%@”", url.lastPathComponent))
        outline.onKey = { [weak self] event in
            guard [36, 49, 76].contains(event.keyCode), event.modifierFlags.isDisjoint(with: [.command, .option, .control]) else { return false }
            self?.openSelected()
            return true
        }
        let menu = NSMenu()
        for (title, action) in [("Open", #selector(openClicked(_:))), ("Copy", #selector(copy(_:))), ("Copy To…", #selector(copyTo(_:)))] {
            let item = menu.addItem(withTitle: text(title), action: action, keyEquivalent: "")
            item.target = self
            item.showIcon(for: title)
        }
        outline.menu = menu

        let scroll = NSScrollView(), line = NSBox(), content = NSView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        line.boxType = .separator
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 11)
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        for (button, title, action) in [(copyButton, "Copy To…", #selector(copyTo(_:))), (unpackButton, "Unpack All", #selector(unpackAll(_:)))] {
            button.title = text(title)
            button.bezelStyle = .push
            button.target = self
            button.action = action
        }
        unpackButton.isHidden = onReveal == nil
        let bar = NSStackView(views: [spinner, status, copyButton, unpackButton])
        bar.distribution = .fill
        bar.setHuggingPriority(.defaultHigh, for: .vertical)
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for part in [scroll, line, bar] { part.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(part) }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor), scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            line.topAnchor.constraint(equalTo: scroll.bottomAnchor), line.leadingAnchor.constraint(equalTo: content.leadingAnchor), line.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bar.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 9), bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14), bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
        ])
        return content
    }

    /// The archive can have been replaced while its window was open.
    func loadIfChanged() {
        guard !isBusy, let new = TextFile.Stamp(url), new != stamp else { return }
        load()
    }

    private func load() {
        stamp = TextFile.Stamp(url)
        problem = nil
        isBusy = true
        let url = url
        Task {
            do {
                items = try await Background.run { Result { try FileOperations.contents(of: url) } }.get()
                outline.reloadData()
                // A single folder around everything would only be in the way.
                if items.count == 1, items[0].isFolder { outline.expandItem(items[0]) }
            } catch {
                items = []
                outline.reloadData()
                problem = error.localizedDescription
            }
            isBusy = false
        }
    }

    private var selected: [ArchiveItem] { outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? ArchiveItem } }

    /// Without what lies in a selected folder anyway.
    /// Asks for the folders above each one: comparing all with all takes seconds with thousands of files.
    static func top(_ items: [ArchiveItem]) -> [ArchiveItem] {
        let paths = Set(items.map(\.path))
        return items.filter { item in
            var above = Substring(item.path)
            while let end = above.lastIndex(of: "/") {
                above = above[..<end]
                if paths.contains(String(above)) { return false }
            }
            return true
        }
    }
    private func top(_ items: [ArchiveItem]) -> [ArchiveItem] { Self.top(items) }

    private func showState() {
        if isBusy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        func files(_ items: [ArchiveItem]) -> Int { items.reduce(0) { $0 + ($1.isFolder ? files($1.children) : 1) } }
        let chosen = top(selected), shown = chosen.isEmpty ? items : chosen
        let size = ArchiveItem.total(shown).formatted(.byteCount(style: .file))
        status.stringValue = problem ?? (items.isEmpty ? "" : text(chosen.isEmpty ? "Files: %@, unpacked %@" : "Selected files: %@, %@", files(shown).formatted(), size))
        copyButton.isEnabled = !isBusy && !items.isEmpty
        unpackButton.isEnabled = !isBusy && !items.isEmpty
    }

    // MARK: Taking files out

    private func takeOut(_ items: [ArchiveItem], forLooking: Bool = false) async throws -> [URL] {
        let url = url, paths = items.map(\.path)
        isBusy = true
        defer { isBusy = false }
        return try await Background.run { Result { try FileOperations.takeOut(paths, from: url, forLooking: forLooking) } }.get()
    }

    private func tell(_ error: any Error) {
        guard let window else { return }
        let alert = NSAlert(error: error)
        alert.beginSheetModal(for: window)
    }

    @objc private func openClicked(_ sender: Any?) {
        if outline.clickedRow >= 0, !outline.selectedRowIndexes.contains(outline.clickedRow) { outline.selectRowIndexes([outline.clickedRow], byExtendingSelection: false) }
        if sender is NSMenuItem || outline.clickedRow >= 0 { openSelected() }
    }

    /// Folders unfold. Files open as a copy that can't be changed.
    private func openSelected() {
        let chosen = selected
        if chosen.count == 1, chosen[0].isFolder {
            if outline.isItemExpanded(chosen[0]) { outline.collapseItem(chosen[0]) } else { outline.expandItem(chosen[0]) }
            return
        }
        let files = chosen.filter { !$0.isFolder }
        guard !files.isEmpty, !isBusy else { return }
        Task {
            do {
                for file in try await takeOut(files, forLooking: true) {
                    if FileOperations.isArchive(file) { ArchiveWindows.shared.show(file, beside: window, onReveal: nil) }
                    else if !NSWorkspace.shared.open(file) { NSSound.beep() }
                }
            } catch { tell(error) }
        }
    }

    private func selectClicked() {
        if outline.clickedRow >= 0, !outline.selectedRowIndexes.contains(outline.clickedRow) { outline.selectRowIndexes([outline.clickedRow], byExtendingSelection: false) }
    }

    @objc func copy(_ sender: Any?) {
        selectClicked()
        let chosen = top(selected)
        guard !chosen.isEmpty, !isBusy else { NSSound.beep(); return }
        Task { do { NSPasteboard.forFiles.write(files: try await takeOut(chosen)) } catch { tell(error) } }
    }

    @objc private func copyTo(_ sender: Any?) {
        if sender is NSMenuItem { selectClicked() }
        let chosen = top(selected).isEmpty ? items : top(selected)
        guard let window, !chosen.isEmpty, !isBusy else { return }
        Task {
            guard let folder = await FolderChooser.choose(title: text("Copy To…"), button: text("Copy"), over: window).first else { return }
            do {
                let files = try await takeOut(chosen)
                _ = await FileChanges.shared.transfer(files, to: folder, move: false, window: window)
                let place = temporaryFolder(of: files[0], chosen[0])
                await Background.run { FileOperations.discardTemporaryFolder(place) }
            } catch { tell(error) }
        }
    }

    private func temporaryFolder(of file: URL, _ item: ArchiveItem) -> URL {
        item.path.split(separator: "/").reduce(file) { place, _ in place.deletingLastPathComponent() }
    }

    @objc private func unpackAll(_ sender: Any?) {
        guard !isBusy else { return }
        isBusy = true
        Task {
            let made = await FileChanges.shared.extract([url], window: window)
            isBusy = false
            guard !made.isEmpty else { return }
            onReveal?(made)
            close()
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool { !isBusy && (!selected.isEmpty || outline.clickedRow >= 0) }

    // MARK: Dragging out

    func outlineView(_ view: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let item = item as? ArchiveItem, !isBusy else { return nil }
        let type = item.isFolder ? UTType.folder : UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data
        let promise = NSFilePromiseProvider(fileType: type.identifier, delegate: self)
        promise.userInfo = item
        return promise
    }

    func outlineView(_ view: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt point: NSPoint, forItems items: [Any]) {
        dragged = items.compactMap { $0 as? ArchiveItem }
        unpacking = nil
    }

    func filePromiseProvider(_ promise: NSFilePromiseProvider, fileNameForType type: String) -> String { (promise.userInfo as? ArchiveItem)?.name ?? "File" }

    func filePromiseProvider(_ promise: NSFilePromiseProvider, writePromiseTo place: URL) async throws {
        guard let item = promise.userInfo as? ArchiveItem else { throw CocoaError(.fileNoSuchFile) }
        // A folder and something inside it: the folder brings it along, the other one needs a copy of its own.
        guard dragged.contains(where: { $0 === item }), top(dragged).count == dragged.count else {
            let file = try await takeOut([item])[0]
            return try await Background.run { Result { try FileOperations.handOver(file, to: place) } }.get()
        }
        let all = dragged
        let work = unpacking ?? Task { Dictionary(uniqueKeysWithValues: zip(all.map(\.path), try await takeOut(all))) }
        unpacking = work
        guard let file = try await work.value[item.path] else { throw CocoaError(.fileNoSuchFile) }
        try await Background.run { Result { try FileOperations.handOver(file, to: place) } }.get()
    }

    // MARK: List

    func outlineView(_ view: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? items.count : (item as? ArchiveItem)?.children.count ?? 0 }
    func outlineView(_ view: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { (item as? ArchiveItem)?.children[index] ?? items[index] }
    func outlineView(_ view: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? ArchiveItem)?.children.isEmpty == false }
    func outlineViewSelectionDidChange(_ notification: Notification) { showState() }

    func outlineView(_ view: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        guard let item = item as? ArchiveItem, let id = column?.identifier else { return nil }
        let cell = view.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? makeCell(id)
        switch id.rawValue {
        case "size": cell.textField?.stringValue = item.size?.formatted(.byteCount(style: .file)) ?? "–"
        case "date": cell.textField?.stringValue = item.date?.formatted(date: .abbreviated, time: .shortened) ?? "–"
        default:
            cell.textField?.stringValue = item.name
            cell.imageView?.image = NSWorkspace.shared.icon(for: item.isFolder ? .folder : UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data)
        }
        return cell
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView(), label = NSTextField(labelWithString: "")
        cell.identifier = id
        label.lineBreakMode = id.rawValue == "name" ? .byTruncatingMiddle : .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        var start = label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2)
        if id.rawValue == "name" {
            let icon = NSImageView()
            icon.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(icon)
            cell.imageView = icon
            start = label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6)
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16), icon.heightAnchor.constraint(equalToConstant: 16),
            ])
        } else {
            label.textColor = .secondaryLabelColor
            if id.rawValue == "size" { label.alignment = .right }
        }
        NSLayoutConstraint.activate([start, label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2), label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        return cell
    }
}
