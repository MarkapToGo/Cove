import AppKit
import CoveCore

/// What stands beside the text of a file: a table for CSV, a tree for settings files. The text stays what is saved.
protocol TextSide: AnyObject {
    var scroll: NSScrollView { get }
    /// What gets the keys.
    var focus: NSView { get }
    var size: CGFloat { get set }
    var search: String { get set }
    /// What the title bar tells, once there is something.
    var summary: String? { get }
    /// The line of the text that makes no sense.
    var badLine: Int? { get }
    var history: UndoManager? { get set }
    /// The text as it is now.
    var onText: (() -> String)? { get set }
    /// Changes the text, where it can be undone like typing. False if that was not possible.
    var onChange: ((TableText.Change) -> Bool)? { get set }
    var onShow: (() -> Void)? { get set }
    /// Reads the text in the background and shows it.
    func read(_ text: String) async
    /// The text is no longer the one that is shown.
    func outdate()
    /// Keeps what is being typed.
    func endEditing()
}

/// One entry on screen. Made when the one it is in is opened.
final class TreeItem {
    let entry: Int, place: Int
    weak var parent: TreeItem?
    var children: [TreeItem]?
    init(_ entry: Int, _ place: Int, _ parent: TreeItem?) { self.entry = entry; self.place = place; self.parent = parent }
}

/// Settings as a tree that can be folded.
final class TreeSide: NSObject, TextSide, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    private static let nameColumn = NSUserInterfaceItemIdentifier("name"), valueColumn = NSUserInterfaceItemIdentifier("value")
    /// Opening more than this at once takes too long.
    private static let mostOpened = 5000

    let scroll = NSScrollView(), view = TreeView()
    var focus: NSView { view }
    var history: UndoManager? { get { view.history } set { view.history = newValue } }
    var onText: (() -> String)?
    var onChange: ((TableText.Change) -> Bool)?
    var onShow: (() -> Void)?
    private let ending: String
    /// Binary files are shown, but not changed.
    let isFixed: Bool

    private(set) var tree: TreeText
    private var root = TreeItem(TreeText.root, 0, nil)
    private var isCurrent = false, isFirst = true
    private var filter: Set<Int>?, filtering: Task<Void, Never>?
    /// What was open before searching.
    private var before: Set<String>?
    private var editing: (field: NSTextField, item: TreeItem, old: String)?
    private var clicked: TreeItem?

    var size: CGFloat = 13 { didSet { if size != oldValue { endEditing(); view.scale(from: oldValue, to: size) { $0 === view.outlineTableColumn } } } }
    var search = "" { didSet { if search != oldValue { look() } } }

    /// While something is being typed in the text, the last tree that made sense stays.
    private(set) var badLine: Int?

    var summary: String? {
        if let line = badLine { return text("Line %@ can’t be read.", line.formatted()) }
        let all = tree.count - 1
        if filter != nil, !search.isEmpty { return text("%@ of %@ entries", found.formatted(), all.formatted()) }
        return all == 1 ? text("1 entry") : text("%@ entries", all.formatted())
    }

    init(ending: String, isFixed: Bool) {
        self.ending = ending
        self.isFixed = isFixed
        tree = TreeText("", ending: ending)
        super.init()
        for (id, title, width) in [(Self.nameColumn, text("Name"), 300), (Self.valueColumn, text("Value"), 440)] as [(NSUserInterfaceItemIdentifier, String, CGFloat)] {
            let column = NSTableColumn(identifier: id)
            column.title = title
            column.width = width
            column.minWidth = 80
            view.addTableColumn(column)
        }
        view.outlineTableColumn = view.tableColumns[0]
        view.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        view.style = .fullWidth
        view.usesAlternatingRowBackgroundColors = true
        view.gridStyleMask = [.solidVerticalGridLineMask]
        view.allowsColumnReordering = false
        view.rowHeight = (size * 1.75).rounded()
        view.dataSource = self
        view.delegate = self
        view.target = self
        view.doubleAction = #selector(doubleClicked(_:))
        view.onCopy = { [weak self] in self?.copyEntry() }
        view.onReturn = { [weak self] in self.map { $0.act(on: $0.view.selectedRow) } }
        let menu = NSMenu()
        menu.delegate = self
        view.menu = menu
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
    }

    // MARK: Showing

    func outdate() { isCurrent = false }

    func read(_ source: String) async {
        let ending = ending, new = await Background.run { TreeText(source, ending: ending) }
        guard !Task.isCancelled, !isCurrent else { return }
        isCurrent = true
        badLine = new.badLine
        if new.badLine != nil, tree.count > 1 { onShow?() } else { adopt(new) }
    }

    private func adopt(_ new: TreeText) {
        endEditing()
        badLine = new.badLine
        let open = openPaths(), selected = item(at: view.selectedRow).map(path)
        tree = new
        root = TreeItem(TreeText.root, 0, nil)
        filter = nil
        view.reloadData()
        if isFirst { openSome(); isFirst = false } else { reopen(open) }
        if let selected, let row = (0..<view.numberOfRows).first(where: { self.item(at: $0).map(path) == selected }) { view.selectRowIndexes([row], byExtendingSelection: false) }
        if !search.isEmpty { look() }
        onShow?()
    }

    private func item(at row: Int) -> TreeItem? { row >= 0 ? view.item(atRow: row) as? TreeItem : nil }

    private func children(_ item: TreeItem) -> [TreeItem] {
        if let known = item.children { return known }
        let made = tree.children(of: item.entry).enumerated().filter { filter?.contains($0.element) ?? true }.map { TreeItem($0.element, $0.offset, item) }
        item.children = made
        return made
    }

    /// Small files are shown whole, of large ones only the first level.
    private func openSome() {
        var level = children(root)
        while !level.isEmpty {
            let next = level.flatMap(children)
            guard view.numberOfRows + next.count <= 60 else { break }
            for item in level where tree.holds(item.entry) { view.expandItem(item) }
            level = next
        }
    }

    /// Entries keep their place in the file as an address. Names can be there twice.
    private func path(_ item: TreeItem) -> String {
        var parts: [String] = [], now: TreeItem? = item
        while let this = now, this.parent != nil { parts.append(tree.name(this.entry) ?? String(this.place)); now = this.parent }
        return parts.reversed().joined(separator: "\u{1}")
    }
    private func openPaths() -> Set<String> { Set((0..<view.numberOfRows).compactMap { item(at: $0) }.filter { view.isItemExpanded($0) }.map(path)) }
    private func reopen(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        var row = 0
        while row < view.numberOfRows { if let item = item(at: row), tree.holds(item.entry), paths.contains(path(item)) { view.expandItem(item) }; row += 1 }
    }

    /// Only what was found, with everything it is in.
    private func look() {
        filtering?.cancel()
        endEditing()
        let wanted = search.trimmingCharacters(in: .whitespaces), tree = tree
        if before == nil { before = openPaths() }
        func put(_ new: Set<Int>?) {
            filter = new
            root = TreeItem(TreeText.root, 0, nil)
            view.reloadData()
        }
        guard !wanted.isEmpty else {
            put(nil)
            reopen(before ?? [])
            before = nil
            onShow?()
            return
        }
        filtering = Task {
            let result = await Background.run { tree.search(wanted) }
            guard !Task.isCancelled else { return }
            put(result.shown)
            found = result.found.count
            if result.shown.count <= Self.mostOpened { view.expandItem(nil, expandChildren: true) }
            onShow?()
        }
    }
    private(set) var found = 0

    func outlineView(_ view: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { children(item as? TreeItem ?? root).count }
    func outlineView(_ view: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { children(item as? TreeItem ?? root)[index] }
    func outlineView(_ view: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? TreeItem).map { tree.holds($0.entry) && tree.size($0.entry) > 0 } ?? false }

    /// What an entry is called: in a list its number, counted from 1.
    private func title(_ item: TreeItem) -> String { tree.name(item.entry) ?? String(item.place + 1) }

    private func shown(_ entry: Int) -> String {
        if tree.holds(entry) { return tree.size(entry) == 1 ? text("1 entry") : text("%@ entries", tree.size(entry).formatted()) }
        return TableSide.shown(tree.value(entry, longest: 400))
    }

    func outlineView(_ view: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        guard let column, let item = item as? TreeItem else { return nil }
        let cell = view.makeView(withIdentifier: column.identifier, owner: nil) as? CellView ?? CellView(column.identifier)
        cell.field.font = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
        let isName = column.identifier == Self.nameColumn
        cell.field.stringValue = isName ? title(item) : shown(item.entry)
        cell.field.textColor = isName ? tree.name(item.entry) == nil ? .tertiaryLabelColor : .labelColor : tree.holds(item.entry) ? .tertiaryLabelColor : .labelColor
        cell.field.delegate = self
        return cell
    }

    // MARK: Editing a value

    @objc private func doubleClicked(_ sender: Any?) { act(on: view.clickedRow) }

    /// Folds what holds others, and edits everything else.
    private func act(on row: Int) {
        guard let item = item(at: row) else { return }
        if tree.holds(item.entry) { if view.isItemExpanded(item) { view.collapseItem(item) } else { view.expandItem(item) } } else { edit(row) }
    }

    private func mayEdit(_ item: TreeItem) -> Bool { !isFixed && badLine == nil && !tree.holds(item.entry) && tree.kind(item.entry) != .data }

    func edit(_ row: Int) {
        endEditing()
        guard let item = item(at: row), mayEdit(item) else { return NSSound.beep() }
        view.scrollRowToVisible(row)
        view.selectRowIndexes([row], byExtendingSelection: false)
        guard let field = (view.view(atColumn: 1, row: row, makeIfNecessary: true) as? CellView)?.field else { return }
        let old = tree.value(item.entry)
        field.stringValue = old
        field.isEditable = true
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        guard view.window?.makeFirstResponder(field) == true else { return }
        editing = (field, item, old)
    }

    func endEditing() { if editing != nil { view.window?.makeFirstResponder(view) } }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(NSResponder.cancelOperation(_:)), let now = editing else { return false }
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
            // Refused if it does not fit there, such as a word in place of a number.
            if isCurrent, let change = tree.changing(now.item.entry, to: value), onChange?(change) == true, let source = onText?() {
                let new = TreeText(source, ending: ending)
                // The same entries at other places in the text.
                if new.badLine == nil, new.count == tree.count { tree = new; isCurrent = true } else { adopt(new) }
            } else { NSSound.beep() }
        }
        now.field.stringValue = shown(now.item.entry)
        if notification.userInfo?["NSTextMovement"] as? Int == NSTextMovement.return.rawValue {
            DispatchQueue.main.async { [self] in _ = view.window?.makeFirstResponder(view) }
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector) { menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self }
        clicked = item(at: view.clickedRow)
        if let clicked {
            if mayEdit(clicked) { add(text("Edit Value"), #selector(editClicked(_:))) }
            if !tree.holds(clicked.entry) { add(text("Copy Value"), #selector(copyValue(_:))) }
            add(text("Copy Name"), #selector(copyName(_:)))
            add(text("Copy Name with Path"), #selector(copyAddress(_:)))
            menu.addItem(.separator())
        }
        add(text("Open All"), #selector(openAll(_:)))
        add(text("Close All"), #selector(closeAll(_:)))
    }

    private func put(_ text: String) {
        NSPasteboard.forFiles.clearContents()
        NSPasteboard.forFiles.setString(text, forType: .string)
    }
    @objc private func editClicked(_ sender: Any?) { if let clicked { edit(view.row(forItem: clicked)) } }
    @objc private func copyValue(_ sender: Any?) { if let clicked { put(tree.value(clicked.entry)) } }
    @objc private func copyName(_ sender: Any?) { if let clicked { put(title(clicked)) } }
    @objc private func copyAddress(_ sender: Any?) { if let clicked { put(address(clicked)) } }

    /// a.b[2], as programs write it. Programs count from 0.
    func address(_ item: TreeItem) -> String {
        var parts: [TreeItem] = [], now: TreeItem? = item
        while let this = now, this.parent != nil { parts.insert(this, at: 0); now = this.parent }
        return parts.reduce("") { result, part in tree.name(part.entry).map { (result.isEmpty ? "" : result + ".") + $0 } ?? result + "[\(part.place)]" }
    }

    /// ⌘C: "name: value".
    private func copyEntry() {
        guard let item = item(at: view.selectedRow) else { return NSSound.beep() }
        put(tree.holds(item.entry) ? title(item) : title(item) + ": " + tree.value(item.entry))
    }

    @objc func openAll(_ sender: Any?) {
        // Of very large files as much as can be shown quickly.
        var row = 0
        while row < view.numberOfRows, view.numberOfRows < Self.mostOpened { if let item = item(at: row), tree.holds(item.entry) { view.expandItem(item) }; row += 1 }
    }
    @objc func closeAll(_ sender: Any?) { view.collapseItem(nil, collapseChildren: true) }
}

/// The tree itself, with the keys of a list.
final class TreeView: NSOutlineView {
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
    override func keyDown(with event: NSEvent) { if [36, 76].contains(event.keyCode) { onReturn?() } else { super.keyDown(with: event) } }
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if let field = responder as? NSTextField, !field.isEditable { return false }
        return super.validateProposedFirstResponder(responder, for: event)
    }
}
