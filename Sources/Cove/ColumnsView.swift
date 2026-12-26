import AppKit
import CoveCore

/// Folders side by side, each column showing what is inside the folder chosen in the one before.
final class ColumnsView: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    typealias Node = FolderViewController.Node

    final class Table: NSTableView {
        var onKey: ((NSEvent) -> Bool)?
        var onFocus: (() -> Void)?
        override func becomeFirstResponder() -> Bool { defer { onFocus?() }; return super.becomeFirstResponder() }
        override func keyDown(with event: NSEvent) { if onKey?(event) != true { super.keyDown(with: event) } }
    }

    final class Column {
        let node: Node, table = Table(), scroll = NSScrollView()
        var nodes: [Node]
        var width: CGFloat
        init(_ node: Node, _ nodes: [Node], width: CGFloat) { self.node = node; self.nodes = nodes; self.width = width }
        var selected: [Node] { table.selectedRowIndexes.filter(nodes.indices.contains).map { nodes[$0] } }
    }

    /// Places the columns next to each other, all as tall as the window.
    private final class Strip: NSView {
        override var isFlipped: Bool { true }
    }

    /// The line between two columns. Dragging it changes the width of the left one.
    private final class Edge: NSView {
        var onDrag: ((CGFloat) -> Void)?
        override func draw(_ dirtyRect: NSRect) {
            NSColor.separatorColor.setFill()
            NSRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height).fill()
        }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
        override func mouseDown(with event: NSEvent) { }
        override func mouseDragged(with event: NSEvent) { onDrag?(event.deltaX) }
    }

    private static let widthKey = "ColumnWidth"
    weak var owner: FolderViewController?
    private(set) var columns: [Column] = []
    private var edges: [Edge] = []
    private let strip = Strip()
    private var preview: FilePreview?
    /// Set while the code itself selects rows.
    private var isArranging = false

    init() {
        super.init(frame: .zero)
        documentView = strip
        hasHorizontalScroller = true
        autohidesScrollers = true
        drawsBackground = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: What is shown

    /// The column with the selection. Folders opened from it stand to its right.
    private var active: Column? { columns.last { !$0.table.selectedRowIndexes.isEmpty } }
    var selected: [Node] { active?.selected ?? [] }
    /// The folder where new files go: the last one that is open.
    var folder: Node? { columns.last?.node }
    var lastCount: Int { columns.last?.nodes.count ?? 0 }
    var focusView: NSView { (active ?? columns.first)?.table ?? self }
    var allTables: [Table] { columns.map(\.table) }

    /// Starts over with one column.
    func start(_ root: Node, _ nodes: [Node]) {
        cut(to: 0)
        add(root, nodes)
    }

    /// A folder was read again, or filtered.
    func update(_ node: Node, _ nodes: [Node]) {
        guard let index = columns.firstIndex(where: { $0.node === node }) else { return }
        let column = columns[index], kept = Set(column.selected.map(ObjectIdentifier.init))
        column.nodes = nodes
        isArranging = true
        column.table.reloadData()
        let rows = IndexSet(nodes.indices.filter { kept.contains(ObjectIdentifier(nodes[$0])) })
        column.table.selectRowIndexes(rows, byExtendingSelection: false)
        isArranging = false
        // The folder whose contents stand to the right may be gone.
        if index + 1 < columns.count, !nodes.contains(where: { $0 === columns[index + 1].node }) { cut(to: index + 1); arrange() }
        else if rows.isEmpty, !kept.isEmpty { clearPreview(); arrange() }
    }

    func select(_ nodes: [Node], scrolling: Bool) {
        guard let first = nodes.first else {
            guard let column = columns.first else { return }
            isArranging = true
            column.table.deselectAll(nil)
            isArranging = false
            opened(from: column)
            return
        }
        guard let column = columns.first(where: { $0.nodes.contains { $0 === first } }) else { return }
        let wanted = Set(nodes.map(ObjectIdentifier.init)), rows = IndexSet(column.nodes.indices.filter { wanted.contains(ObjectIdentifier(column.nodes[$0])) })
        if rows != column.table.selectedRowIndexes || active !== column {
            isArranging = true
            column.table.selectRowIndexes(rows, byExtendingSelection: false)
            isArranging = false
            opened(from: column)
        }
        if scrolling, let row = rows.first { column.table.scrollRowToVisible(row) }
    }

    /// The selection in a column changed, so what stands to its right does too.
    private func opened(from column: Column) {
        guard let index = columns.firstIndex(where: { $0 === column }) else { return }
        let chosen = column.selected, isSame = chosen.count == 1 && index + 1 < columns.count && columns[index + 1].node === chosen[0]
        if isSame {
            // Back in an earlier column: its folder stays open, but nothing in it is selected any more.
            cut(to: index + 2)
            isArranging = true
            columns[index + 1].table.deselectAll(nil)
            isArranging = false
        } else {
            cut(to: index + 1)
            if chosen.count == 1, let file = chosen[0].item {
                if file.isFolder, !file.isSymbolicLink {
                    add(chosen[0], chosen[0].children ?? [])
                    owner?.load(chosen[0])
                } else { showPreview(of: file) }
            }
        }
        arrange()
        owner?.columnsChanged()
        layoutSubtreeIfNeeded()
        strip.scrollToVisible(NSRect(x: strip.bounds.width - 1, y: 0, width: 1, height: 1))
        column.table.scrollToVisible(NSRect(x: 0, y: column.table.visibleRect.minY, width: 1, height: 1))
    }

    private func cut(to count: Int) {
        clearPreview()
        guard columns.count > count else { return }
        let gone = columns[count...], hadFocus = gone.contains { window?.firstResponder === $0.table }
        for column in gone {
            column.scroll.removeFromSuperview()
            if count > 0 { owner?.unload(column.node) }
        }
        columns.removeSubrange(count...)
        while edges.count > columns.count { edges.removeLast().removeFromSuperview() }
        if hadFocus, let last = columns.last { window?.makeFirstResponder(last.table) }
    }

    private func add(_ node: Node, _ nodes: [Node]) {
        guard let owner else { return }
        let saved = CGFloat(UserDefaults.standard.double(forKey: Self.widthKey))
        let column = Column(node, nodes, width: saved >= 120 ? saved : 230), table = column.table
        let only = NSTableColumn(identifier: .init(ListOrder.Key.name.rawValue))
        only.resizingMask = .autoresizingMask
        table.addTableColumn(only)
        table.headerView = nil
        table.style = .inset
        table.rowSizeStyle = .custom
        table.rowHeight = 22
        table.intercellSpacing = NSSize(width: 6, height: 0)
        table.backgroundColor = .clear
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        // Known first, because the table asks for its rows at once.
        columns.append(column)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked(_:))
        table.registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        table.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        table.setDraggingSourceOperationMask([.copy, .move, .generic, .delete], forLocal: false)
        table.setAccessibilityLabel(FileManager.default.displayName(atPath: node.url.path))
        let menu = NSMenu()
        menu.delegate = owner
        table.menu = menu
        table.onFocus = { [weak owner] in owner?.onFocus?() }
        table.onKey = { [weak self, weak column] in if let column { self?.handleKey($0, in: column) ?? false } else { false } }
        column.scroll.documentView = table
        column.scroll.hasVerticalScroller = true
        column.scroll.autohidesScrollers = true
        column.scroll.drawsBackground = false
        strip.addSubview(column.scroll)
        let edge = Edge()
        edge.onDrag = { [weak self, weak column] change in
            guard let self, let column else { return }
            column.width = min(600, max(120, column.width + change))
            UserDefaults.standard.set(Double(column.width), forKey: Self.widthKey)
            arrange()
        }
        edges.append(edge)
        strip.addSubview(edge)
        arrange()
    }

    // MARK: Layout

    override func layout() { super.layout(); arrange() }

    private func arrange() {
        let top = contentView.contentInsets.top, height = max(0, contentView.bounds.height - top)
        var left: CGFloat = 0
        for (column, edge) in zip(columns, edges) {
            column.scroll.frame = NSRect(x: left, y: 0, width: column.width, height: height)
            left += column.width
            edge.frame = NSRect(x: left - 3, y: 0, width: 7, height: height)
            left += 1
        }
        if let preview {
            preview.frame = NSRect(x: left, y: 0, width: 260, height: height)
            left += 260
        }
        let size = NSSize(width: max(left, contentView.bounds.width), height: height)
        if strip.frame.size != size { strip.setFrameSize(size) }
    }

    // MARK: Preview

    private func showPreview(of file: FileItem) {
        let shown = FilePreview(file, scale: window?.backingScaleFactor ?? 2)
        preview = shown
        strip.addSubview(shown)
    }

    private func clearPreview() {
        preview?.removeFromSuperview()
        preview = nil
    }

    // MARK: Keys and clicks

    private func handleKey(_ event: NSEvent, in column: Column) -> Bool {
        guard let index = columns.firstIndex(where: { $0 === column }) else { return false }
        if event.modifierFlags.isDisjoint(with: [.command, .option, .control]) {
            if event.keyCode == 124 {
                guard index + 1 < columns.count, !columns[index + 1].nodes.isEmpty else { return true }
                let next = columns[index + 1]
                window?.makeFirstResponder(next.table)
                next.table.selectRowIndexes([0], byExtendingSelection: false)
                return true
            }
            if event.keyCode == 123 {
                guard index > 0 else { return true }
                window?.makeFirstResponder(columns[index - 1].table)
                opened(from: columns[index - 1])
                return true
            }
        }
        return owner?.handleKey(event) ?? false
    }

    private func column(of table: NSTableView?) -> Column? { columns.first { $0.table === table } }

    @objc private func doubleClicked(_ sender: NSTableView) {
        guard let column = column(of: sender), column.nodes.indices.contains(sender.clickedRow) else { return }
        let node = column.nodes[sender.clickedRow], inTabs = NSApp.currentEvent?.modifierFlags.contains(.command) == true
        // The contents of a folder are on screen already.
        if inTabs || node.item?.isFolder != true { owner?.open([node], inTabs: inTabs) }
    }

    /// The item a menu was opened on. Beside all items, the folder of that column becomes the last one.
    func clicked(_ menu: NSMenu) -> Node? {
        guard let column = columns.first(where: { $0.table.menu === menu }) else { return nil }
        if column.nodes.indices.contains(column.table.clickedRow) { return column.nodes[column.table.clickedRow] }
        isArranging = true
        column.table.deselectAll(nil)
        isArranging = false
        opened(from: column)
        return nil
    }

    func cell(of node: Node, scrolling: Bool = true) -> FileCell? {
        for column in columns {
            guard let row = column.nodes.firstIndex(where: { $0 === node }), row < column.table.numberOfRows else { continue }
            if scrolling { column.table.scrollRowToVisible(row) }
            return column.table.view(atColumn: 0, row: row, makeIfNecessary: scrolling) as? FileCell
        }
        return nil
    }

    /// Every row on screen, for changes in how files look.
    func eachVisible(_ work: (FileCell, FileItem) -> Void) {
        for column in columns {
            column.table.enumerateAvailableRowViews { row, index in
                if let cell = row.view(atColumn: 0) as? FileCell, column.nodes.indices.contains(index), let file = column.nodes[index].item { work(cell, file) }
            }
        }
    }

    // MARK: Table

    func numberOfRows(in table: NSTableView) -> Int { column(of: table)?.nodes.count ?? 0 }

    func tableView(_ table: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let node = column(of: table)?.nodes[row], let file = node.item, let owner else { return nil }
        let id = NSUserInterfaceItemIdentifier("columnName")
        let cell = table.makeView(withIdentifier: id, owner: nil) as? FileCell ?? FileCell(.name, id)
        owner.fill(cell, with: file)
        cell.pointsOn = file.isFolder && !file.isSymbolicLink
        return cell
    }

    func tableView(_ table: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? { column(of: table)?.nodes[row].item?.name }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isArranging, let column = column(of: notification.object as? NSTableView) else { return }
        opened(from: column)
    }

    // MARK: Drag and drop

    func tableView(_ table: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? { column(of: table)?.nodes[row].url as NSURL? }

    func tableView(_ table: NSTableView, draggingSession session: NSDraggingSession, willBeginAt point: NSPoint, forRowIndexes rows: IndexSet) {
        guard let column = column(of: table) else { return }
        owner?.draggedURLs = rows.map { column.nodes[$0].url }
    }

    func tableView(_ table: NSTableView, draggingSession session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) { owner?.dragEnded(operation) }

    private func dropFolder(_ table: NSTableView, _ row: Int) -> Node? {
        guard let column = column(of: table) else { return nil }
        return column.nodes.indices.contains(row) && column.nodes[row].item?.isFolder == true ? column.nodes[row] : column.node
    }

    func tableView(_ table: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard let owner, let folder = dropFolder(table, operation == .on ? row : -1) else { return [] }
        if folder === column(of: table)?.node { table.setDropRow(-1, dropOperation: .on) }
        return owner.dropRules.operation(for: info, into: folder.url)
    }

    func tableView(_ table: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let owner, let folder = dropFolder(table, row) else { return false }
        return owner.accept(info, into: folder.url)
    }
}

/// The last column when a file is selected: a picture of it and the most important facts.
private final class FilePreview: NSView {
    private var request: ThumbnailStore.Request?

    init(_ file: FileItem, scale: CGFloat) {
        super.init(frame: .zero)
        let picture = NSImageView(), name = NSTextField(wrappingLabelWithString: file.name)
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.image = IconStore.shared.icon(for: file) { [weak picture, weak self] icon in if self?.request?.isDone != true { picture?.image = icon } }
        request = ThumbnailStore.shared.request(for: file, side: 200, scale: scale) { [weak picture] in picture?.image = $0 }
        name.font = .systemFont(ofSize: 14, weight: .semibold)
        name.alignment = .center
        name.maximumNumberOfLines = 4
        let facts = [file.kind, file.size?.formatted(.byteCount(style: .file)), file.modified.map { text("Modified %@", $0.formatted(date: .abbreviated, time: .shortened)) }].compactMap(\.self)
        let detail = NSTextField(wrappingLabelWithString: facts.joined(separator: "\n"))
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .center
        let stack = NSStackView(views: [picture, name, detail])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            picture.widthAnchor.constraint(equalToConstant: 200), picture.heightAnchor.constraint(equalToConstant: 200),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20), stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 24),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { request?.cancel() } }
}
