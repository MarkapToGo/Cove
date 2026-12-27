import AppKit
import CoveCore

/// Folders visited lately. Kept only on this Mac.
enum RecentFolders {
    private static let key = "RecentFolders"
    static var all: [URL] { (UserDefaults.standard.stringArray(forKey: key) ?? []).map { URL(filePath: $0, directoryHint: .isDirectory) } }

    static func add(_ url: URL) {
        let path = url.path(percentEncoded: false)
        let others = all.map { $0.path(percentEncoded: false) }.filter { $0 != path }
        UserDefaults.standard.set(Array(([path] + others).prefix(60)), forKey: key)
        // The Trash is no folder anyone works in.
        guard !url.pathComponents.contains(".Trash") else { return }
        use.visit(url.path)
        UserDefaults.standard.set(use.saved, forKey: useKey)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
        UserDefaults.standard.removeObject(forKey: useKey)
        use = FolderUse()
        NotificationCenter.default.post(name: changed, object: nil)
    }

    // MARK: For the sidebar

    static let changed = Notification.Name("CoveRecentFoldersChanged")
    private static let useKey = "FolderUse"
    /// How much each folder is used.
    private(set) static var use: FolderUse = {
        if let saved = UserDefaults.standard.dictionary(forKey: useKey) as? [String: [Double]] { return FolderUse(saved: saved) }
        // The first time: from the list for quick jump, so the section isn't empty.
        var use = FolderUse()
        for (index, url) in all.enumerated().reversed() { use.visit(url.path, at: .now.addingTimeInterval(-3600 * Double(index + 1))) }
        return use
    }()

    static func forget(_ url: URL) {
        use.forget(url.path)
        UserDefaults.standard.set(use.saved, forKey: useKey)
        UserDefaults.standard.set(all.filter { $0.path != url.path }.map { $0.path(percentEncoded: false) }, forKey: key)
        NotificationCenter.default.post(name: changed, object: nil)
    }
}

/// ⌘K: type a few letters to go to any folder or run any command.
final class QuickJump: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    struct Entry {
        enum Target { case folder(URL), command(NSMenuItem) }
        let title: String
        let detail: String
        let image: NSImage?
        let target: Target
        let bonus: Int
        /// The name on disk, where the shown one is a translation.
        var other: String?
    }

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    static let shared = QuickJump()

    private let field = NSTextField()
    private let table = NSTableView()
    private let message = NSTextField(labelWithString: text("Nothing found. Type part of a folder name or command."))
    private var panel: Panel?
    private weak var parent: NSWindow?
    private var onGo: ((URL, _ inTab: Bool) -> Void)?
    private var folder = URL.homeDirectory
    private var known: [Entry] = []
    private(set) var shown: [Entry] = []
    private let search = NSMetadataQuery()
    private var found: [Entry] = []

    // MARK: Opening and closing

    func open(over window: NSWindow, folder: URL, nearby: [(String, URL)], places: [(String, URL)], onGo: @escaping (URL, Bool) -> Void) {
        if panel?.isVisible == true { close(); return }
        // Ask the menus now, while the browser window is still in front.
        let commands = Self.commands()
        let panel = panel ?? makePanel()
        self.panel = panel
        self.folder = folder
        self.onGo = onGo
        parent = window
        var seen = Set<String>()
        func folders(_ urls: [(String, URL)], _ bonus: Int) -> [Entry] {
            urls.filter { seen.insert($0.1.standardizedFileURL.path).inserted }.map { Self.entry($0.1, title: $0.0, bonus: bonus) }
        }
        known = folders(places, 60)
        known += folders(RecentFolders.all.map { (FileManager.default.displayName(atPath: $0.path), $0) }, 40)
        known += folders(nearby, 50)
        known += commands
        found = []
        field.stringValue = ""
        update()
        let frame = window.frame
        panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.maxY - panel.frame.height - min(110, frame.height / 6)))
        window.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    func close() {
        search.stop()
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        guard let panel, panel.isVisible else { return }
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    /// Clicking elsewhere in Cove closes it.
    func windowDidResignKey(_ notification: Notification) { if NSApp.isActive { close() } }

    private static func entry(_ url: URL, title: String, bonus: Int) -> Entry {
        let path = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        return Entry(title: title, detail: path, image: NSWorkspace.shared.icon(for: .folder), target: .folder(url), bonus: bonus, other: url.lastPathComponent)
    }

    private static func commands() -> [Entry] {
        var entries: [Entry] = []
        func collect(_ menu: NSMenu, _ prefix: String) {
            menu.update()
            for item in menu.items where !item.isHidden && !item.isSeparatorItem {
                if let submenu = item.submenu {
                    // System menus such as Services are not Cove's commands.
                    if submenu !== NSApp.servicesMenu { collect(submenu, menu === NSApp.mainMenu ? "" : "\(item.title): ") }
                } else if item.isEnabled, let action = item.action, action != #selector(BrowserWindowController.quickJump(_:)) {
                    entries.append(Entry(title: prefix + item.title, detail: shortcut(of: item), image: NSImage(systemSymbolName: "command", accessibilityDescription: nil), target: .command(item), bonus: 0))
                }
            }
        }
        if let menu = NSApp.mainMenu { collect(menu, "") }
        return entries
    }

    private static func shortcut(of item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        let flags = item.keyEquivalentModifierMask
        let marks = [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")].filter { flags.contains($0.0) }.map(\.1).joined()
        let names = ["\u{8}": "⌫", "\u{F700}": "↑", "\u{F701}": "↓", "\r": "↩"]
        return marks + (names[item.keyEquivalent] ?? item.keyEquivalent.uppercased())
    }

    private func makePanel() -> Panel {
        let panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 380), styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(button)?.isHidden = true }
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.animationBehavior = .utilityWindow

        let back = NSVisualEffectView()
        back.material = .menu
        back.state = .active
        field.placeholderString = text("Go to a folder or run a command")
        field.font = .systemFont(ofSize: 20)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        let line = NSBox()
        line.boxType = .separator
        table.addTableColumn(NSTableColumn(identifier: .init("entry")))
        table.headerView = nil
        table.rowHeight = 30
        table.style = .inset
        table.backgroundColor = .clear
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked(_:))
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        message.textColor = .secondaryLabelColor
        for part in [field, line, scroll, message] as [NSView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            back.addSubview(part)
        }
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: back.topAnchor, constant: 14),
            field.leadingAnchor.constraint(equalTo: back.leadingAnchor, constant: 18), field.trailingAnchor.constraint(equalTo: back.trailingAnchor, constant: -18),
            line.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 12),
            line.leadingAnchor.constraint(equalTo: back.leadingAnchor), line.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 4), scroll.bottomAnchor.constraint(equalTo: back.bottomAnchor, constant: -6),
            scroll.leadingAnchor.constraint(equalTo: back.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            message.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), message.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
        panel.contentView = back
        NotificationCenter.default.addObserver(self, selector: #selector(searchFinished), name: .NSMetadataQueryDidFinishGathering, object: search)
        return panel
    }

    // MARK: Finding

    func controlTextDidChange(_ notification: Notification) {
        found = []
        update()
        search.stop()
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        perform(#selector(startSearch), with: nil, afterDelay: 0.15)
    }

    /// Asks Spotlight for folders on all disks it knows on this Mac.
    @objc private func startSearch() {
        let query = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard query.count > 1, !query.contains("/") else { return }
        search.predicate = NSPredicate(format: "kMDItemContentType == 'public.folder' && (kMDItemFSName CONTAINS[cd] %@ || kMDItemDisplayName CONTAINS[cd] %@)", query, query)
        search.searchScopes = [NSMetadataQueryLocalComputerScope]
        search.start()
    }

    @objc private func searchFinished() {
        search.stop()
        let items = (0..<min(search.resultCount, 5000)).compactMap { search.result(at: $0) as? NSMetadataItem }
        let paths = items.compactMap { item in (item.value(forAttribute: NSMetadataItemPathKey) as? String).map { (path: $0, item: item) } }
        let hidden = [NSHomeDirectory() + "/Library/", "/Library/", "/System/", "/usr/", "/opt/", "/private/"]
        let old = Set(known.compactMap { if case .folder(let url) = $0.target { url.standardizedFileURL.path } else { nil } })
        // Insides of apps, code packages and the system are not places people look for.
        found = paths.filter { path, _ in
            !old.contains(path) && !hidden.contains(where: path.hasPrefix) && !["/.", ".app/", "/node_modules/", "/Library/Caches/"].contains(where: path.contains)
        }
            .prefix(400).map { Self.entry(URL(filePath: $0, directoryHint: .isDirectory), title: $1.value(forAttribute: NSMetadataItemDisplayNameKey) as? String ?? ($0 as NSString).lastPathComponent, bonus: 0) }
        update()
    }

    private func update() {
        let query = field.stringValue
        let selected = table.selectedRow
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            shown = Array(known.filter { if case .folder = $0.target { true } else { false } }.prefix(40))
        } else {
            let scored = (known + found).compactMap { entry in [entry.title, entry.other].compactMap { $0.flatMap { NameMatch.score(query, $0) } }.max().map { (entry, $0 + entry.bonus) } }
            shown = scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.detail.count < $1.0.detail.count }.prefix(60).map(\.0)
            if query.hasPrefix("/") || query.hasPrefix("~"), let url = TypedPath.url(query, in: folder), let target = DirectoryReader.folderTarget(of: url) {
                shown.insert(Self.entry(target, title: target.path(percentEncoded: false), bonus: 0), at: 0)
            }
        }
        table.reloadData()
        message.isHidden = !shown.isEmpty
        if !shown.isEmpty { select(found.isEmpty ? 0 : max(0, min(selected, shown.count - 1))) }
    }

    private func select(_ row: Int) {
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    // MARK: Choosing

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown(_:)): if table.selectedRow + 1 < shown.count { select(table.selectedRow + 1) }
        case #selector(NSResponder.moveUp(_:)): if table.selectedRow > 0 { select(table.selectedRow - 1) }
        case #selector(NSResponder.insertNewline(_:)): choose(table.selectedRow)
        case #selector(NSResponder.cancelOperation(_:)): close()
        default:
            // Command-Return opens a tab.
            guard NSApp.currentEvent?.keyCode == 36 else { return false }
            choose(table.selectedRow, inTab: true)
        }
        return true
    }

    @objc private func clicked(_ sender: Any?) {
        choose(table.clickedRow, inTab: NSApp.currentEvent?.modifierFlags.contains(.command) == true)
    }

    private func choose(_ row: Int, inTab: Bool = false) {
        guard shown.indices.contains(row) else { NSSound.beep(); return }
        let entry = shown[row], window = parent, go = onGo
        close()
        window?.makeKeyAndOrderFront(nil)
        switch entry.target {
        case .folder(let url): go?(url, inTab || NSApp.currentEvent?.modifierFlags.contains(.command) == true)
        case .command(let item):
            guard let action = item.action else { return }
            // The window has to be in front again before it can receive the command.
            DispatchQueue.main.async { NSApp.sendAction(action, to: item.target, from: item) }
        }
    }

    func numberOfRows(in table: NSTableView) -> Int { shown.count }

    func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let cell = table.makeView(withIdentifier: .init("entry"), owner: nil) as? EntryCell ?? EntryCell()
        cell.show(shown[row])
        return cell
    }

    private final class EntryCell: NSTableCellView {
        private let detail = NSTextField(labelWithString: "")

        init() {
            super.init(frame: .zero)
            identifier = .init("entry")
            let icon = NSImageView(), title = NSTextField(labelWithString: "")
            title.lineBreakMode = .byTruncatingTail
            title.font = .systemFont(ofSize: 13, weight: .medium)
            detail.textColor = .secondaryLabelColor
            detail.font = .systemFont(ofSize: 11)
            detail.lineBreakMode = .byTruncatingHead
            detail.alignment = .right
            detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            title.setContentCompressionResistancePriority(.init(400), for: .horizontal)
            imageView = icon
            textField = title
            for part in [icon, title, detail] as [NSView] {
                part.translatesAutoresizingMaskIntoConstraints = false
                addSubview(part)
                part.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
            }
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2), icon.widthAnchor.constraint(equalToConstant: 18), icon.heightAnchor.constraint(equalToConstant: 18),
                title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
                detail.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 16), detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        func show(_ entry: Entry) {
            textField?.stringValue = entry.title
            detail.stringValue = entry.detail
            imageView?.image = entry.image
        }
    }
}
