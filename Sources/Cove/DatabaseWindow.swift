import AppKit
import CoveCore

/// All open databases.
final class DatabaseWindows {
    static let shared = DatabaseWindows()
    private(set) var open: [DatabaseWindowController] = []

    /// False if the file can't be read as a database.
    func show(_ url: URL, beside other: NSWindow?) async -> Bool {
        if let known = open.first(where: { $0.url == url }) { known.window?.makeKeyAndOrderFront(nil); return true }
        let loaded = Database(url)
        guard let tables = try? await loaded.allTables() else { return false }
        if let known = open.first(where: { $0.url == url }) { known.window?.makeKeyAndOrderFront(nil); return true }
        let controller = DatabaseWindowController(url, loaded, tables)
        controller.onClose = { [weak self, weak controller] in self?.open.removeAll { $0 === controller } }
        if let other = open.last?.window ?? other { controller.window?.setFrameTopLeftPoint(NSPoint(x: other.frame.minX + 40, y: other.frame.maxY - 40)) } else { controller.window?.center() }
        open.append(controller)
        controller.window?.makeKeyAndOrderFront(nil)
        return true
    }
}

/// The tables of a database, and the rows of one of them. Only for looking.
final class DatabaseWindowController: ScaledWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSToolbarDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    private static let searchItem = NSToolbarItem.Identifier("search"), page = 200, mostPages = 60, mostCopied = 10_000

    let url: URL
    var onClose: (() -> Void)?
    let names = NSTableView(), view = CellsView()
    private let message = NSTextField(wrappingLabelWithString: "")
    private weak var searchField: NSSearchToolbarItem?
    private var database: Database
    private(set) var tables: [Database.Table]
    private var stamps: [TextFile.Stamp?]

    private(set) var look: Database.Look?
    /// The rows of this look, and all of the table.
    private(set) var count = 0, all = 0
    private var pages: [Int: [[Database.Cell]]] = [:], asked: Set<Int> = []
    private var looking: Task<Void, Never>?
    private var areNumbers: Set<Int> = []
    /// The table whose columns are on show. While another one is still being read, that is not the one in `look`.
    private var shownTable: String?
    private var size = Scale.size

    init(_ url: URL, _ database: Database, _ tables: [Database.Table]) {
        self.url = url
        self.database = database
        self.tables = tables
        stamps = Self.stamps(url)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        super.init(window: window)
        window.title = url.lastPathComponent
        window.representedURL = url
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 520, height: 260)
        window.tabbingMode = .disallowed
        window.delegate = self
        let split = NSSplitViewController(), left = NSSplitViewItem(sidebarWithViewController: Self.holding(makeNames())), right = NSSplitViewItem(viewController: Self.holding(makeRows()))
        left.minimumThickness = 140
        left.maximumThickness = 400
        left.canCollapse = false
        split.addSplitViewItem(left)
        split.addSplitViewItem(right)
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1000, height: 640))
        split.splitView.setPosition(210, ofDividerAt: 0)
        let toolbar = NSToolbar(identifier: "database")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        NotificationCenter.default.addObserver(self, selector: #selector(lookForChanges), name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(scaleChanged), name: Scale.changed, object: nil)
        names.reloadData()
        if let first = tables.firstIndex(where: { !$0.isView }) ?? tables.indices.first { names.selectRowIndexes([first], byExtendingSelection: false) } else { tell(text("This database has no tables.")) }
        window.makeFirstResponder(names)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func windowWillClose(_ notification: Notification) {
        looking?.cancel()
        database.stop()
        NotificationCenter.default.removeObserver(self)
        onClose?()
    }

    private static func holding(_ view: NSView) -> NSViewController {
        let controller = NSViewController()
        controller.view = view
        return controller
    }

    private func makeNames() -> NSView {
        names.addTableColumn(NSTableColumn(identifier: .init("table")))
        names.headerView = nil
        names.style = .sourceList
        names.rowSizeStyle = .default
        names.dataSource = self
        names.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = names
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        return scroll
    }

    private func makeRows() -> NSView {
        view.style = .fullWidth
        view.usesAlternatingRowBackgroundColors = true
        view.gridStyleMask = [.solidVerticalGridLineMask]
        view.allowsMultipleSelection = true
        view.allowsColumnReordering = false
        view.columnAutoresizingStyle = .noColumnAutoresizing
        view.rowHeight = (size * 1.75).rounded()
        view.dataSource = self
        view.delegate = self
        view.onCopy = { [weak self] in self?.copyRows(nil) }
        let menu = NSMenu()
        menu.delegate = self
        view.menu = menu
        let scroll = NSScrollView(), holder = NSView()
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.isHidden = true
        for part in [scroll, message] as [NSView] { part.translatesAutoresizingMaskIntoConstraints = false; holder.addSubview(part) }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: holder.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: holder.topAnchor), scroll.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            message.centerXAnchor.constraint(equalTo: holder.centerXAnchor), message.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: holder.widthAnchor, constant: -60),
        ])
        return holder
    }

    private func tell(_ note: String?) { message.stringValue = note ?? ""; message.isHidden = note == nil }

    // MARK: One table

    private var font: NSFont { .monospacedDigitSystemFont(ofSize: size, weight: .regular) }
    private var columns: [String] { tables.first { $0.name == look?.table }?.columns ?? [] }

    /// Shows a table from its start.
    private func open(_ new: Database.Look, keepsColumns: Bool = false) {
        looking?.cancel()
        database.stop()
        let isOther = !keepsColumns || shownTable != new.table, database = database, old = look
        look = new
        looking = Task {
            do {
                let all = isOther || new.search.isEmpty ? try await database.count(.init(table: new.table)) : self.all
                let count = new.search.isEmpty ? all : try await database.count(new), first = try await database.rows(new, from: 0, count: Self.page)
                guard !Task.isCancelled else { return }
                (self.all, self.count, pages, asked) = (all, count, [0: first], [0])
                if isOther { makeColumns(first); shownTable = new.table }
                showOrder()
                view.reloadData()
                if old != new { view.scrollRowToVisible(0) }
                tell(count > 0 ? nil : new.search.isEmpty ? text("This table is empty.") : text("Nothing found."))
            } catch is CancellationError { return } catch {
                guard !Task.isCancelled else { return }
                (self.all, count, pages, asked) = (0, 0, [:], [])
                makeColumns([])
                shownTable = nil
                tell(text("This table can’t be read.") + "\n" + error.localizedDescription)
            }
            showCount()
        }
    }

    private func showNothing() {
        looking?.cancel()
        (look, shownTable, all, count, pages, asked) = (nil, nil, 0, 0, [:], [])
        makeColumns([])
        view.reloadData()
        tell(text("This database has no tables."))
        window?.subtitle = ""
    }

    private func showCount() {
        let rows = count < all ? text("%@ of %@ rows", count.formatted(), all.formatted()) : all == 1 ? text("1 row") : text("%@ rows", all.formatted())
        window?.subtitle = rows + ", " + (columns.count == 1 ? text("1 column") : text("%@ columns", columns.count.formatted())) + ", " + text("view only")
    }

    private func makeColumns(_ some: [[Database.Cell]]) {
        for column in view.tableColumns { view.removeTableColumn(column) }
        let attributes: [NSAttributedString.Key: Any] = [.font: font], names = Array(columns.prefix(TableSide.mostColumns))
        areNumbers = Set(names.indices.filter { index in
            let filled = some.lazy.compactMap { $0.indices.contains(index) ? $0[index] : nil }.filter { $0 != .nothing }
            return !filled.isEmpty && filled.allSatisfy { if case .number = $0 { true } else { false } }
        })
        for (index, name) in names.enumerated() {
            let column = NSTableColumn(identifier: .init(String(index)))
            let widest = some.prefix(100).map { (Self.shown($0.indices.contains(index) ? $0[index] : .nothing).prefix(60) as NSString).size(withAttributes: attributes).width }.max() ?? 0
            column.title = name
            column.headerToolTip = name
            column.minWidth = 30
            column.maxWidth = 4000
            column.width = min(max(widest + 18, (name as NSString).size(withAttributes: attributes).width + 26, 50), 340 * Scale.factor).rounded(.up)
            if areNumbers.contains(index) { column.headerCell.alignment = .right }
            view.addTableColumn(column)
        }
    }

    private static func shown(_ cell: Database.Cell) -> String {
        switch cell {
        case .nothing: "–"
        case .number(let text), .text(let text): TableSide.shown(text)
        case .data(let size): text("Data, %@", Int64(size).formatted(.byteCount(style: .file)))
        }
    }

    /// Reads the rows around one that comes into view.
    private func cells(_ row: Int) -> [Database.Cell]? {
        let page = row / Self.page
        if let known = pages[page] { return known.indices.contains(row % Self.page) ? known[row % Self.page] : nil }
        guard let look, asked.insert(page).inserted else { return nil }
        let database = database
        Task {
            let new = try? await database.rows(look, from: page * Self.page, count: Self.page)
            guard look == self.look, database === self.database else { return }
            guard let new else { asked.remove(page); return }
            if pages.count >= Self.mostPages, let far = pages.keys.max(by: { abs($0 - page) < abs($1 - page) }) { pages[far] = nil; asked.remove(far) }
            pages[page] = new
            // A search may have left fewer rows by now.
            guard page * Self.page < count else { return }
            view.reloadData(forRowIndexes: IndexSet(page * Self.page..<min(count, (page + 1) * Self.page)), columnIndexes: IndexSet(view.tableColumns.indices))
        }
        return nil
    }

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === names ? tables.count : count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        if tableView === names {
            let id = NSUserInterfaceItemIdentifier("table"), cell = names.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? Self.nameCell(id), table = tables[row]
            cell.textField?.stringValue = table.name
            cell.imageView?.image = NSImage(systemSymbolName: table.isView ? "eye" : "tablecells", accessibilityDescription: nil)
            cell.toolTip = table.name
            return cell
        }
        guard let column, let index = Int(column.identifier.rawValue) else { return nil }
        let cell = view.makeView(withIdentifier: column.identifier, owner: nil) as? CellView ?? CellView(column.identifier)
        let cells = cells(row), value = cells.flatMap { $0.indices.contains(index) ? $0[index] : nil }
        cell.field.font = font
        cell.field.stringValue = value.map(Self.shown) ?? ""
        cell.field.alignment = areNumbers.contains(index) ? .right : .natural
        switch value {
        case .nothing, .data: cell.field.textColor = .tertiaryLabelColor
        default: cell.field.textColor = .labelColor
        }
        return cell
    }

    private static func nameCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView(), field = NSTextField(labelWithString: ""), image = NSImageView()
        cell.identifier = id
        field.lineBreakMode = .byTruncatingMiddle
        for part in [image, field] as [NSView] { part.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(part) }
        cell.textField = field
        cell.imageView = image
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), image.widthAnchor.constraint(equalToConstant: 18), image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            field.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6), field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2), field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard notification.object as? NSTableView === names, tables.indices.contains(names.selectedRow) else { return }
        let name = tables[names.selectedRow].name
        guard name != look?.table else { return }
        searchField?.searchField.stringValue = ""
        open(.init(table: name))
    }

    /// Once: up, twice: down, a third time: as in the file.
    func tableView(_ tableView: NSTableView, didClick column: NSTableColumn) {
        guard tableView === view, var new = look, let index = Int(column.identifier.rawValue), columns.indices.contains(index) else { return }
        if new.order != columns[index] { (new.order, new.ascending) = (columns[index], true) } else if new.ascending { new.ascending = false } else { (new.order, new.ascending) = (nil, true) }
        open(new, keepsColumns: true)
    }

    private func showOrder() {
        for (index, column) in view.tableColumns.enumerated() {
            let isOrder = look?.order != nil && columns.indices.contains(index) && columns[index] == look?.order
            view.setIndicatorImage(isOrder ? NSImage(named: look?.ascending == true ? "NSAscendingSortIndicator" : "NSDescendingSortIndicator") : nil, in: column)
        }
    }

    // MARK: Searching

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.sidebarTrackingSeparator, .flexibleSpace, ScaleControl.item, Self.searchItem] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == ScaleControl.item { return ScaleControl.toolbarItem() }
        guard id == Self.searchItem else { return nil }
        let item = NSSearchToolbarItem(itemIdentifier: id)
        item.searchField.delegate = self
        item.searchField.placeholderString = text("Search")
        item.preferredWidthForSearchField = 200
        searchField = item
        return item
    }

    @objc func filterFolder(_ sender: Any?) { searchField?.beginSearchInteraction() }
    func controlTextDidChange(_ notification: Notification) { if let field = notification.object as? NSSearchField { search(field.stringValue) } }
    func search(_ wanted: String) {
        guard var new = look else { return }
        new.search = wanted.trimmingCharacters(in: .whitespaces)
        if new != look { open(new, keepsColumns: true) }
    }

    @objc private func scaleChanged() {
        let old = size
        size = Scale.size
        view.scale(from: old, to: size)
    }

    // MARK: Copying

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard view.clickedRow >= 0 else { return }
        if view.clickedColumn >= 0 {
            let item = menu.addItem(withTitle: text("Copy Cell"), action: #selector(copyCell(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = [view.clickedRow, view.clickedColumn]
        }
        let chosen = targets.count
        menu.addItem(withTitle: chosen == 1 ? text("Copy Row") : text("Copy %@ Rows", chosen.formatted()), action: #selector(copyRows(_:)), keyEquivalent: "").target = self
    }

    private var targets: IndexSet {
        let row = view.clickedRow
        return row >= 0 && !view.selectedRowIndexes.contains(row) ? [row] : view.selectedRowIndexes
    }

    private static func whole(_ cell: Database.Cell) -> String {
        switch cell {
        case .nothing: ""
        case .number(let text), .text(let text): text
        case .data: shown(cell)
        }
    }

    /// Cells on screen may be cut, so the whole one is read again.
    @objc private func copyCell(_ sender: NSMenuItem) {
        guard let place = sender.representedObject as? [Int], let look else { return }
        let database = database
        Task {
            guard let row = try? await database.rows(look, from: place[0], count: 1, longest: .max).first, row.indices.contains(place[1]) else { return NSSound.beep() }
            put(Self.whole(row[place[1]]))
        }
    }

    @objc func copyRows(_ sender: Any?) {
        let chosen = targets, database = database
        guard let look, !chosen.isEmpty else { return NSSound.beep() }
        guard chosen.count <= Self.mostCopied else {
            let alert = NSAlert()
            alert.messageText = text("These are too many rows to copy.")
            alert.informativeText = text("Up to %@ rows can be copied at once.", Self.mostCopied.formatted())
            Task { _ = await FileChanges.shared.show(alert, window) }
            return
        }
        Task {
            var lines: [String] = []
            for range in chosen.rangeView {
                guard let rows = try? await database.rows(look, from: range.lowerBound, count: range.count, longest: .max) else { return NSSound.beep() }
                lines += rows.map { TableSide.line($0.map(Self.whole)) }
            }
            put(lines.joined(separator: "\n"))
        }
    }

    private func put(_ text: String) {
        NSPasteboard.forFiles.clearContents()
        NSPasteboard.forFiles.setString(text, forType: .string)
    }

    // MARK: Changes from outside

    /// Changes may stand beside the file first.
    private static func stamps(_ url: URL) -> [TextFile.Stamp?] { ["", "-wal"].map { TextFile.Stamp(URL(filePath: url.path(percentEncoded: false) + $0)) } }

    @objc func lookForChanges() {
        let new = Self.stamps(url)
        guard new != stamps, new[0] != nil else { return }
        stamps = new
        let url = url
        Task {
            let fresh = Database(url)
            guard let tables = try? await fresh.allTables() else { return }
            database.stop()
            (database, self.tables) = (fresh, tables)
            let name = look?.table
            names.reloadData()
            guard let place = tables.firstIndex(where: { $0.name == name }) ?? tables.indices.first else { return showNothing() }
            let isGone = tables[place].name != name
            if isGone { look = nil }
            names.selectRowIndexes([place], byExtendingSelection: false)
            // The other table can be at the same place in the list. Then nothing tells that it was selected.
            if let look { open(look) } else if isGone { open(.init(table: tables[place].name)) }
        }
    }
}
