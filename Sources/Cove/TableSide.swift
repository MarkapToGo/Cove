import AppKit
import CoveCore

/// The cells of a CSV file as a table. The text stays what is saved: every change here is one in the text.
final class TableSide: NSObject, TextSide, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    /// More columns than this are slow to show, and nobody reads them.
    static let mostColumns = 300
    private static let numberColumn = NSUserInterfaceItemIdentifier("number")

    let scroll = NSScrollView()
    let view = CellsView()
    var onChange: ((TableText.Change) -> Bool)?
    var onText: (() -> String)?
    var onShow: (() -> Void)?
    var focus: NSView { view }
    var history: UndoManager? { get { view.history } set { view.history = newValue } }
    /// Every text is a table of some kind.
    var badLine: Int? { nil }
    /// Whether the table shows the text as it is now.
    private var isCurrent = false

    private(set) var table = TableText("")
    /// The rows on screen, in their order.
    private(set) var rows: [Int] = []
    private var hasTitles = false
    /// What the user chose. Otherwise the file decides.
    private var wantsTitles: Bool?
    private(set) var order: (column: Int, ascending: Bool)?
    var search = "" { didSet { if search != oldValue { arrange() } } }
    /// Only there while rows are being found and sorted.
    private var arranging: Task<Void, Never>?
    private var areNumbers: Set<Int> = []
    private var editing: (field: NSTextField, row: Int, column: Int, old: String)?
    private var clicked: (row: Int, column: Int)?

    var size: CGFloat = 13 { didSet { if size != oldValue { endEditing(); view.scale(from: oldValue, to: size) } } }
    var allRows: Int { table.count - (hasTitles ? 1 : 0) }
    var columns: Int { min(table.width, Self.mostColumns) }

    override init() {
        super.init()
        view.style = .fullWidth
        view.usesAlternatingRowBackgroundColors = true
        view.gridStyleMask = [.solidVerticalGridLineMask]
        view.allowsMultipleSelection = true
        view.allowsColumnReordering = false
        view.columnAutoresizingStyle = .noColumnAutoresizing
        view.dataSource = self
        view.delegate = self
        view.target = self
        view.doubleAction = #selector(doubleClicked(_:))
        view.onCopy = { [weak self] in self?.copyRows(nil) }
        view.onReturn = { [weak self] in
            guard let self, view.selectedRow >= 0, columns > 0 else { return }
            edit(view.selectedRow, 0)
        }
        for place in [view, view.headerView] as [NSView?] {
            let menu = NSMenu()
            menu.delegate = self
            place?.menu = menu
        }
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
    }

    var summary: String? {
        guard table.count > 0 else { return nil }
        let all = allRows, shown = rows.count
        let high = shown < all ? text("%@ of %@ rows", shown.formatted(), all.formatted()) : all == 1 ? text("1 row") : text("%@ rows", all.formatted())
        let wide = table.width > columns ? text("the first %@ of %@ columns", columns.formatted(), table.width.formatted()) : columns == 1 ? text("1 column") : text("%@ columns", columns.formatted())
        return high + ", " + wide
    }

    // MARK: Showing

    func outdate() { isCurrent = false }

    func read(_ source: String) async {
        let new = await Background.run { TableText(source) }
        guard !Task.isCancelled, !isCurrent else { return }
        // Before this text counts as read: what is being typed belongs to the table as it was.
        endEditing()
        guard !Task.isCancelled, !isCurrent else { return }
        isCurrent = true
        show(new)
    }

    /// Changes the text. Gives back the cells of the new one, or nil if nothing changed.
    private func change(_ make: (TableText) -> TableText.Change?) -> TableText? {
        guard let source = onText?() else { return nil }
        let separator = table.separator
        guard let change = make(isCurrent ? table : TableText(source, separator: separator)), onChange?(change) == true, let new = onText?() else { return nil }
        isCurrent = true
        return TableText(new, separator: separator)
    }

    func show(_ new: TableText) {
        endEditing()
        let titles = wantsTitles ?? new.looksTitled, isOther = new.width != table.width || titles != hasTitles || view.tableColumns.isEmpty || titles && self.titles(of: new) != self.titles(of: table)
        table = new
        hasTitles = titles && new.count > 0
        if let order, order.column >= new.width { self.order = nil }
        // Until the new order is found, the row numbers are those of the table before. None may lead past the end of this one.
        if rows.contains(where: { $0 >= new.count }) {
            rows.removeAll { $0 >= new.count }
            view.reloadData()
        }
        if isOther { rebuild() }
        arrange()
    }

    private func titles(of table: TableText) -> [String] { table.count == 0 ? [] : (0..<min(table.width, Self.mostColumns)).map { table.value(0, $0, longest: 200) } }

    private var everyRow: [Int] { Array((hasTitles ? 1 : 0)..<max(table.count, hasTitles ? 1 : 0)) }

    /// Finds and sorts. Large tables take a moment, so that happens in the background.
    private func arrange() {
        arranging?.cancel()
        let all = everyRow, table = table, search = search.trimmingCharacters(in: .whitespaces), order = order
        guard !search.isEmpty || order != nil else { return put(all) }
        arranging = Task {
            let found = await Background.run {
                let found = search.isEmpty ? all : table.rows(all, containing: search)
                return order.map { table.sorted(found, by: $0.column, ascending: $0.ascending) } ?? found
            }
            if !Task.isCancelled { put(found) }
        }
    }

    private func put(_ new: [Int]) {
        arranging = nil
        endEditing()
        let selected = Set(view.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil })
        rows = new
        view.reloadData()
        view.selectRowIndexes(selected.isEmpty ? [] : IndexSet(new.indices.filter { selected.contains(new[$0]) }), byExtendingSelection: false)
        onShow?()
    }

    /// A, B, … Z, AA, AB, … like in every spreadsheet.
    static func letters(_ column: Int) -> String {
        var rest = column + 1, name = ""
        while rest > 0 { name = String(UnicodeScalar(UInt8(65 + (rest - 1) % 26))) + name; rest = (rest - 1) / 26 }
        return name
    }

    private var font: NSFont { .monospacedDigitSystemFont(ofSize: size, weight: .regular) }

    private func rebuild() {
        endEditing()
        for column in view.tableColumns { view.removeTableColumn(column) }
        view.rowHeight = (size * 1.75).rounded()
        let some = Array(everyRow.prefix(200)), attributes: [NSAttributedString.Key: Any] = [.font: font]
        areNumbers = Set((0..<columns).filter { table.numbers(in: $0, of: some) != nil })
        func add(_ id: NSUserInterfaceItemIdentifier, _ title: String, _ width: CGFloat) -> NSTableColumn {
            let column = NSTableColumn(identifier: id)
            column.title = title
            column.width = width
            column.minWidth = 30
            column.maxWidth = 4000
            view.addTableColumn(column)
            return column
        }
        let digits = String(repeating: "0", count: max(2, String(allRows).count))
        let number = add(Self.numberColumn, "", (digits as NSString).size(withAttributes: attributes).width + 16)
        number.resizingMask = []
        for index in 0..<columns {
            let title = hasTitles ? table.value(0, index, longest: 200) : Self.letters(index)
            let widest = some.map { (Self.shown(table.value($0, index, longest: 60)) as NSString).size(withAttributes: attributes).width }.max() ?? 0
            let head = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium)]).width + 26
            let column = add(NSUserInterfaceItemIdentifier(String(index)), title, min(max(widest + 18, head, 50), 340 * size / Scale.normal).rounded(.up))
            column.headerToolTip = title
            if areNumbers.contains(index) { column.headerCell.alignment = .right }
        }
        showOrder()
        view.reloadData()
    }

    private func index(of column: NSTableColumn?) -> Int? { column.flatMap { Int($0.identifier.rawValue) } }

    /// Line ends inside a cell would hide the rest of it.
    static func shown(_ value: String) -> String { value.contains(where: \.isNewline) ? value.split(whereSeparator: \.isNewline).joined(separator: " ⏎ ") : value }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column, rows.indices.contains(row) else { return nil }
        let cell = view.makeView(withIdentifier: column.identifier, owner: nil) as? CellView ?? CellView(column.identifier)
        cell.field.font = font
        guard let index = index(of: column) else {
            cell.field.stringValue = String(rows[row] + (hasTitles ? 0 : 1))
            cell.field.textColor = .tertiaryLabelColor
            cell.field.alignment = .right
            return cell
        }
        cell.field.stringValue = Self.shown(table.value(rows[row], index, longest: 400))
        cell.field.alignment = areNumbers.contains(index) ? .right : .natural
        cell.field.delegate = self
        return cell
    }

    // MARK: Sorting

    /// Once: up, twice: down, a third time: the order in the file. The file itself is not sorted.
    func tableView(_ tableView: NSTableView, didClick column: NSTableColumn) {
        guard let index = index(of: column) else { order = nil; showOrder(); arrange(); return }
        order = switch order {
        case let now? where now.column == index: now.ascending ? (index, false) : nil
        default: (index, true)
        }
        showOrder()
        arrange()
    }

    private func showOrder() {
        for column in view.tableColumns {
            let isOrder = order.map { $0.column == index(of: column) } ?? false
            view.setIndicatorImage(isOrder ? NSImage(named: order?.ascending == true ? "NSAscendingSortIndicator" : "NSDescendingSortIndicator") : nil, in: column)
        }
    }

    // MARK: Editing a cell

    @objc private func doubleClicked(_ sender: Any?) {
        guard view.clickedRow >= 0, view.clickedColumn >= 0, let column = index(of: view.tableColumns[view.clickedColumn]) else { return }
        edit(view.clickedRow, column)
    }

    /// Starts typing in a cell: a row on screen, and a column of the file.
    func edit(_ row: Int, _ column: Int) {
        endEditing()
        guard rows.indices.contains(row), (0..<columns).contains(column) else { return }
        view.scrollRowToVisible(row)
        view.scrollColumnToVisible(column + 1)
        view.selectRowIndexes([row], byExtendingSelection: false)
        guard let field = (view.view(atColumn: column + 1, row: row, makeIfNecessary: true) as? CellView)?.field else { return }
        let old = table.value(rows[row], column)
        field.stringValue = old
        field.isEditable = true
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        guard view.window?.makeFirstResponder(field) == true else { return }
        editing = (field, rows[row], column, old)
    }

    /// Keeps what is being typed.
    func endEditing() { if editing != nil { view.window?.makeFirstResponder(view) } }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(NSResponder.cancelOperation(_:)), let now = editing else { return false }
        // Back to what it was.
        now.field.stringValue = now.old
        endEditing()
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let now = editing, notification.object as? NSTextField === now.field else { return }
        editing = nil
        let value = now.field.stringValue
        now.field.isEditable = false
        now.field.drawsBackground = false
        if value != now.old {
            let wasCurrent = isCurrent, new = change { table in
                // The text may have changed since. Then the cell has to be the same one still.
                now.row < table.count && table.value(now.row, now.column) == now.old ? table.changing(now.row, now.column, to: value) : nil
            }
            // If the text was another one by then, the rows are others too.
            if let new { if wasCurrent, new.count == table.count { adopt(new) } else { show(new) } } else { NSSound.beep() }
        }
        guard now.row < table.count else { return }
        now.field.stringValue = Self.shown(table.value(now.row, now.column, longest: 400))
        guard let place = rows.firstIndex(of: now.row) else { return }
        switch notification.userInfo?["NSTextMovement"] as? Int {
        case NSTextMovement.tab.rawValue: move(to: place, now.column + 1)
        case NSTextMovement.backtab.rawValue: move(to: place, now.column - 1)
        case NSTextMovement.return.rawValue: move(to: nil, 0)
        default: break
        }
    }

    /// Not before the field is done with its own ending.
    private func move(to row: Int?, _ column: Int) {
        DispatchQueue.main.async { [self] in
            if let row, (0..<columns).contains(column) { edit(row, column) } else { view.window?.makeFirstResponder(view) }
        }
    }

    /// The same rows with other cells. They keep their order while the user works on them.
    private func adopt(_ new: TableText) {
        let titlesChanged = hasTitles && titles(of: new) != titles(of: table), isWider = new.width != table.width
        table = new
        if titlesChanged || isWider { rebuild() }
        onShow?()
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector) { menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self }
        if menu === view.menu, rows.indices.contains(view.clickedRow) {
            let column = view.clickedColumn >= 0 ? index(of: view.tableColumns[view.clickedColumn]) : nil
            clicked = column.map { (view.clickedRow, $0) }
            if column != nil {
                add(text("Edit Cell"), #selector(editClicked(_:)))
                add(text("Copy Cell"), #selector(copyCell(_:)))
            }
            let count = targets.count
            add(count == 1 ? text("Copy Row") : text("Copy %@ Rows", count.formatted()), #selector(copyRows(_:)))
            menu.addItem(.separator())
            add(text("Add Row Below"), #selector(addRow(_:)))
            add(count == 1 ? text("Delete Row") : text("Delete %@ Rows", count.formatted()), #selector(deleteRows(_:)))
            menu.addItem(.separator())
        }
        add(text("First Row Has the Titles"), #selector(changeTitles(_:)))
        menu.items.last?.state = hasTitles ? .on : .off
    }

    /// The rows a command is about: the clicked one, or all selected ones if it is among them.
    private var targets: IndexSet {
        let row = view.clickedRow
        return row >= 0 && !view.selectedRowIndexes.contains(row) ? [row] : view.selectedRowIndexes
    }

    @objc private func editClicked(_ sender: Any?) { if let clicked { edit(clicked.row, clicked.column) } }

    @objc private func copyCell(_ sender: Any?) {
        guard let clicked, rows.indices.contains(clicked.row) else { return }
        NSPasteboard.forFiles.clearContents()
        NSPasteboard.forFiles.setString(table.value(rows[clicked.row], clicked.column), forType: .string)
    }

    /// As text with tabs, which every spreadsheet takes apart again.
    static func line(_ cells: [String]) -> String {
        cells.map { $0.contains { $0 == "\t" || $0 == "\"" || $0.isNewline } ? "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : $0 }.joined(separator: "\t")
    }

    @objc func copyRows(_ sender: Any?) {
        let chosen = targets.filter { rows.indices.contains($0) }
        guard !chosen.isEmpty else { return NSSound.beep() }
        let lines = chosen.map { row in Self.line((0..<table.width).map { table.value(rows[row], $0) }) }
        NSPasteboard.forFiles.clearContents()
        NSPasteboard.forFiles.setString(lines.joined(separator: "\n"), forType: .string)
    }

    @objc func addRow(_ sender: Any?) {
        let chosen = targets.last, wasCurrent = isCurrent
        endEditing()
        // The rows on screen are not those of the text yet, or others are about to come that don't know the new one.
        guard wasCurrent, arranging == nil else { return NSSound.beep() }
        guard let place = chosen, rows.indices.contains(place) else { return }
        let row = rows[place]
        guard let new = change({ $0.addingRow(below: row) }) else { return NSSound.beep() }
        guard new.count == table.count + 1 else { return show(new) }
        table = new
        rows = rows.map { $0 > row ? $0 + 1 : $0 }
        rows.insert(row + 1, at: place + 1)
        view.reloadData()
        onShow?()
        edit(place + 1, 0)
    }

    @objc func deleteRows(_ sender: Any?) {
        let chosen = targets, wasCurrent = isCurrent
        endEditing()
        guard wasCurrent else { return NSSound.beep() }
        let gone = Set(chosen.compactMap { rows.indices.contains($0) ? rows[$0] : nil })
        guard !gone.isEmpty, let new = change({ $0.deleting(IndexSet(gone)) }) else { return NSSound.beep() }
        view.deselectAll(nil)
        show(new)
    }

    @objc func changeTitles(_ sender: Any?) {
        endEditing()
        wantsTitles = !hasTitles
        show(table)
    }
}

/// The table itself, with the keys of a list.
final class CellsView: NSTableView {
    var onCopy: (() -> Void)?, onReturn: (() -> Void)?
    var history: UndoManager?
    override var undoManager: UndoManager? { history ?? super.undoManager }
    @objc func undo(_ sender: Any?) { history?.undo() }
    @objc func redo(_ sender: Any?) { history?.redo() }
    @objc func copy(_ sender: Any?) { onCopy?() }
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): history?.canUndo == true
        case #selector(redo(_:)): history?.canRedo == true
        case #selector(copy(_:)): selectedRow >= 0
        default: super.validateUserInterfaceItem(item)
        }
    }
    override func keyDown(with event: NSEvent) {
        if [36, 76].contains(event.keyCode) { onReturn?() } else { super.keyDown(with: event) }
    }
    /// A click in the field being edited belongs to it.
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if let field = responder as? NSTextField, !field.isEditable { return false }
        return super.validateProposedFirstResponder(responder, for: event)
    }
}

/// One cell. Placed by hand, as there can be thousands on screen.
class CellView: NSTableCellView {
    let field = NSTextField(labelWithString: "")

    init(_ id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.allowsExpansionToolTips = true
        field.focusRingType = .none
        addSubview(field)
        textField = field
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let height = min(field.intrinsicContentSize.height, bounds.height)
        field.frame = NSRect(x: 0, y: ((bounds.height - height) / 2).rounded(), width: bounds.width, height: height)
    }
}
