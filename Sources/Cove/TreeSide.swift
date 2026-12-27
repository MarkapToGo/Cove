import AppKit
import CoveCore

/// What stands beside the text of a file: a table for CSV, a tree for settings files. The text stays what is saved.
protocol TextSide: AnyObject {
    var scroll: NSScrollView { get }
    /// The list with everything around it.
    var panel: NSView { get }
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

extension TextSide { var panel: NSView { scroll } }

/// One entry on screen. Made when the one it is in is opened.
final class TreeItem {
    let entry: Int, place: Int
    weak var parent: TreeItem?
    var children: [TreeItem]?
    init(_ entry: Int, _ place: Int, _ parent: TreeItem?) { self.entry = entry; self.place = place; self.parent = parent }
}

/// Settings as a tree that can be folded.
final class TreeSide: NSObject, TextSide, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    private static let nameColumn = NSUserInterfaceItemIdentifier("name"), valueColumn = NSUserInterfaceItemIdentifier("value"), noteColumn = NSUserInterfaceItemIdentifier("note")
    /// Opening more than this at once takes too long.
    private static let mostOpened = 5000

    let scroll = NSScrollView(), view = TreeView(), panel: NSView
    let adder = NSPopUpButton(frame: .zero, pullsDown: true), remover = NSButton(), place = NSTextField(labelWithString: "")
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
    private var editing: (field: NSTextField, item: TreeItem, old: String, isName: Bool)?
    /// Just added: after its name comes its value.
    private var isNew = false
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
        panel = NSView()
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
        view.onDelete = { [weak self] in self.map { $0.delete($0.item(at: $0.view.selectedRow)) } }
        let menu = NSMenu()
        menu.delegate = self
        view.menu = menu
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        makePanel()
    }

    /// Below the tree: add, delete, and where the chosen entry is.
    private func makePanel() {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        adder.menu = menu
        adder.isBordered = false
        (adder.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        adder.toolTip = text("Add Entry")
        adder.setAccessibilityLabel(text("Add Entry"))
        remover.isBordered = false
        remover.image = NSImage(systemSymbolName: "minus", accessibilityDescription: text("Delete Entry"))
        remover.toolTip = text("Delete Entry")
        remover.target = self
        remover.action = #selector(deleteChosen(_:))
        place.font = .systemFont(ofSize: 11)
        place.textColor = .secondaryLabelColor
        place.lineBreakMode = .byTruncatingHead
        place.isSelectable = true
        place.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        fillAdder(menu)
        let line = NSBox(), bar = NSStackView(views: isFixed ? [place] : [adder, remover, place])
        line.boxType = .separator
        bar.spacing = 8
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        for part in [scroll, line, bar] as [NSView] { part.translatesAutoresizingMaskIntoConstraints = false; panel.addSubview(part) }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: panel.topAnchor), scroll.leadingAnchor.constraint(equalTo: panel.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            line.topAnchor.constraint(equalTo: scroll.bottomAnchor), line.leadingAnchor.constraint(equalTo: panel.leadingAnchor), line.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            bar.topAnchor.constraint(equalTo: line.bottomAnchor), bar.leadingAnchor.constraint(equalTo: panel.leadingAnchor), bar.trailingAnchor.constraint(lessThanOrEqualTo: panel.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: panel.bottomAnchor), bar.heightAnchor.constraint(equalToConstant: 26),
            adder.widthAnchor.constraint(equalToConstant: 22), remover.widthAnchor.constraint(equalToConstant: 18),
        ])
        showPlace()
    }

    private func showPlace() {
        let chosen = item(at: view.selectedRow)
        place.stringValue = chosen.map(address) ?? ""
        remover.isEnabled = chosen != nil && mayRearrange
        adder.isEnabled = mayRearrange && search.isEmpty
    }

    func outlineViewSelectionDidChange(_ notification: Notification) { showPlace() }

    // MARK: Showing

    func outdate() { isCurrent = false }

    func read(_ source: String) async {
        let ending = ending, (new, hasNotes) = await Background.run { let new = TreeText(source, ending: ending); return (new, new.hasNotes()) }
        guard !Task.isCancelled, !isCurrent else { return }
        // Before this text counts as read: what is being typed belongs to the tree as it was.
        endEditing()
        isCurrent = true
        showNotes(hasNotes || view.tableColumns.count > 2 && new.badLine != nil)
        badLine = new.badLine
        if new.badLine != nil, tree.count > 1 { showPlace(); onShow?() } else { adopt(new) }
    }

    /// Comments have a column of their own, where there are some.
    private func showNotes(_ isWanted: Bool) {
        guard isWanted != (view.tableColumns.count > 2) else { return }
        endEditing()
        if isWanted {
            let column = NSTableColumn(identifier: Self.noteColumn), all = max(scroll.contentSize.width, 600)
            column.title = text("Comment")
            column.minWidth = 80
            view.tableColumns[0].width = min(view.tableColumns[0].width, all * 0.32)
            view.tableColumns[1].width = all * 0.3
            column.width = all * 0.38
            view.addTableColumn(column)
        } else { view.removeTableColumn(view.tableColumns[2]) }
        view.sizeLastColumnToFit()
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
        showPlace()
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

    /// Folded groups tell what is in them.
    private func shown(_ item: TreeItem) -> String {
        let entry = item.entry
        guard tree.holds(entry) else { return TableSide.shown(tree.value(entry, longest: 400)) }
        let size = tree.size(entry) == 1 ? text("1 entry") : text("%@ entries", tree.size(entry).formatted())
        return tree.size(entry) == 0 || view.isItemExpanded(item) ? size : size + "  –  " + tree.preview(entry)
    }

    private static func symbol(_ kind: TreeText.Kind) -> String {
        switch kind {
        case .object: "curlybraces"
        case .list: "list.number"
        case .text: "textformat"
        case .number: "number"
        case .word: "switch.2"
        case .date: "calendar"
        case .data: "doc"
        }
    }

    private func ink(_ entry: Int) -> NSColor {
        guard CodeInk.isOn else { return .labelColor }
        return switch tree.kind(entry) {
        case .text: CodeInk.color(.string)
        case .number, .date: CodeInk.color(.number)
        case .word: CodeInk.color(.keyword)
        case .object, .list, .data: .tertiaryLabelColor
        }
    }

    /// Whether a value is on or off. Nil for all others.
    private func isOn(_ entry: Int) -> Bool? { tree.kind(entry) == .word ? ["true": true, "false": false][tree.value(entry, longest: 8).lowercased()] : nil }

    func outlineView(_ view: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        guard let column, let item = item as? TreeItem else { return nil }
        let cell = view.makeView(withIdentifier: column.identifier, owner: nil) as? TreeCell ?? TreeCell(column.identifier)
        cell.field.font = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
        cell.field.delegate = self
        cell.toolTip = nil
        switch column.identifier {
        case Self.nameColumn:
            cell.field.stringValue = title(item)
            cell.field.textColor = tree.name(item.entry) == nil ? .tertiaryLabelColor : .labelColor
            cell.icon.image = NSImage(systemSymbolName: Self.symbol(tree.kind(item.entry)), accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size * 0.8, weight: .regular))
            cell.iconWidth = (size * 1.5).rounded()
        case Self.noteColumn:
            let note = tree.note(item.entry)
            cell.field.stringValue = note.map(TableSide.shown) ?? ""
            cell.field.textColor = .secondaryLabelColor
            cell.toolTip = note
        default:
            cell.field.stringValue = shown(item)
            cell.field.textColor = tree.holds(item.entry) ? .tertiaryLabelColor : ink(item.entry)
            let isOn = isOn(item.entry)
            cell.check.isHidden = isOn == nil
            cell.field.isHidden = isOn != nil
            if let isOn {
                cell.check.state = isOn ? .on : .off
                cell.check.attributedTitle = NSAttributedString(string: " " + tree.value(item.entry), attributes: [.font: cell.field.font ?? .systemFont(ofSize: size), .foregroundColor: ink(item.entry)])
                cell.check.isEnabled = mayEdit(item)
                cell.check.target = self
                cell.check.action = #selector(checked(_:))
            }
        }
        return cell
    }

    func outlineViewItemDidExpand(_ notification: Notification) { reloadValue(notification.userInfo?["NSObject"]) }
    func outlineViewItemDidCollapse(_ notification: Notification) { reloadValue(notification.userInfo?["NSObject"]) }
    private func reloadValue(_ item: Any?) {
        guard editing == nil, let item, case let row = view.row(forItem: item), row >= 0 else { return }
        view.reloadData(forRowIndexes: [row], columnIndexes: [1])
    }
    /// Everything in sight, without folding or moving anything.
    private func refresh() {
        let rows = view.rows(in: view.visibleRect)
        if let range = Range(rows), !range.isEmpty { view.reloadData(forRowIndexes: IndexSet(range), columnIndexes: IndexSet(view.tableColumns.indices)) }
        showPlace()
    }

    // MARK: Editing a value

    @objc private func doubleClicked(_ sender: Any?) { act(on: view.clickedRow) }

    /// Folds what holds others, and edits everything else.
    private func act(on row: Int) {
        guard let item = item(at: row) else { return }
        if tree.holds(item.entry) { if view.isItemExpanded(item) { view.collapseItem(item) } else { view.expandItem(item) } } else { edit(row) }
    }

    private func mayEdit(_ item: TreeItem) -> Bool { !isFixed && badLine == nil && !tree.holds(item.entry) && tree.kind(item.entry) != .data }

    private var mayRearrange: Bool { !isFixed && tree.canRearrange && badLine == nil }

    @objc private func checked(_ sender: NSButton) { if let item = item(at: view.row(for: sender)) { toggle(item) } }

    /// Turns on into off, written the same way.
    func toggle(_ item: TreeItem) {
        endEditing()
        let old = tree.value(item.entry)
        guard mayEdit(item), let isOn = isOn(item.entry) else { return NSSound.beep() }
        let new = isOn ? "false" : "true"
        if !set(item, to: old == old.uppercased() ? new.uppercased() : old.first?.isUppercase == true ? new.capitalized : new) { NSSound.beep() }
        refresh()
    }

    /// Puts a new value into the text. False if it does not fit there, such as a word in place of a number.
    private func set(_ item: TreeItem, to value: String) -> Bool {
        guard isCurrent, let change = tree.changing(item.entry, to: value) else { return false }
        return put(change)
    }

    /// For changes that leave all entries where they are. They only stand at other places in the text.
    private func put(_ change: TableText.Change) -> Bool {
        guard onChange?(change) == true, let source = onText?() else { return false }
        let new = TreeText(source, ending: ending)
        if new.badLine == nil, new.count == tree.count { tree = new; isCurrent = true } else { adopt(new) }
        return true
    }

    func edit(_ row: Int, name isName: Bool = false) {
        endEditing()
        guard let item = item(at: row), isName ? mayRearrange && tree.name(item.entry) != nil : mayEdit(item) else { return NSSound.beep() }
        if !isName, isOn(item.entry) != nil { return toggle(item) }
        view.scrollRowToVisible(row)
        view.selectRowIndexes([row], byExtendingSelection: false)
        guard let field = (view.view(atColumn: isName ? 0 : 1, row: row, makeIfNecessary: true) as? CellView)?.field else { return }
        let old = isName ? title(item) : tree.value(item.entry)
        field.stringValue = old
        field.isEditable = true
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        guard view.window?.makeFirstResponder(field) == true else { return }
        editing = (field, item, old, isName)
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
            let isDone = now.isName ? isCurrent && tree.renaming(now.item.entry, to: value).map(put) == true : set(now.item, to: value)
            if !isDone { NSSound.beep() }
        }
        guard now.item.entry < tree.count else { isNew = false; return }
        now.field.stringValue = now.isName ? title(now.item) : shown(now.item)
        let goesOn = isNew && now.isName && [.text, .number].contains(tree.kind(now.item.entry))
        isNew = false
        if notification.userInfo?["NSTextMovement"] as? Int == NSTextMovement.return.rawValue {
            DispatchQueue.main.async { [self] in
                _ = view.window?.makeFirstResponder(view)
                refresh()
                if goesOn, case let row = view.row(forItem: now.item), row >= 0 { edit(row) }
            }
        } else { refresh() }
    }

    // MARK: Adding and deleting

    /// Where a new entry goes: into an open group, else behind the chosen entry.
    private func goal(_ item: TreeItem?) -> (holder: TreeItem, sibling: TreeItem?) {
        guard let item, let parent = item.parent else { return (root, nil) }
        if tree.holds(item.entry), view.isItemExpanded(item) || tree.size(item.entry) == 0, !tree.kinds(for: item.entry).isEmpty { return (item, nil) }
        return (parent, item)
    }

    func add(_ kind: TreeText.New, at item: TreeItem?) {
        endEditing()
        let (holder, sibling) = goal(item)
        guard mayRearrange, isCurrent, search.isEmpty, let added = tree.adding(kind, named: text("new"), to: holder.entry, after: sibling?.entry), onChange?(added.change) == true, let source = onText?() else { return NSSound.beep() }
        adopt(TreeText(source, ending: ending))
        isCurrent = true
        var now = root
        for place in added.path {
            if now !== root { view.expandItem(now) }
            guard let next = children(now).first(where: { $0.place == place }) else { return }
            now = next
        }
        let row = view.row(forItem: now)
        guard row >= 0 else { return }
        view.selectRowIndexes([row], byExtendingSelection: false)
        view.scrollRowToVisible(row)
        if tree.name(now.entry) != nil { edit(row, name: true); isNew = true } else if [.text, .number].contains(kind) { edit(row) }
    }

    func delete(_ item: TreeItem?) {
        endEditing()
        guard let item, mayRearrange, isCurrent, let change = tree.deleting(item.entry), case let row = view.row(forItem: item), onChange?(change) == true, let source = onText?() else { return NSSound.beep() }
        view.deselectAll(nil)
        adopt(TreeText(source, ending: ending))
        isCurrent = true
        if view.numberOfRows > 0 { view.selectRowIndexes([min(max(row, 0), view.numberOfRows - 1)], byExtendingSelection: false) }
    }

    @objc private func deleteChosen(_ sender: Any?) { delete(item(at: view.selectedRow)) }
    @objc private func deleteClicked(_ sender: Any?) { delete(clicked) }
    @objc private func renameClicked(_ sender: Any?) { if let clicked { edit(view.row(forItem: clicked), name: true) } }

    private static func title(_ kind: TreeText.New) -> String {
        switch kind {
        case .text: text("Text")
        case .number: text("Number")
        case .word: text("On or Off")
        case .object: text("Group")
        case .list: text("List")
        }
    }
    private final class Wish { let kind: TreeText.New, item: TreeItem?; init(_ kind: TreeText.New, _ item: TreeItem?) { self.kind = kind; self.item = item } }
    @objc private func addWished(_ sender: NSMenuItem) { if let wish = sender.representedObject as? Wish { add(wish.kind, at: wish.item) } }

    private func addKinds(to menu: NSMenu, at item: TreeItem?) {
        for kind in tree.kinds(for: goal(item).holder.entry) {
            let choice = menu.addItem(withTitle: Self.title(kind), action: #selector(addWished(_:)), keyEquivalent: "")
            choice.target = self
            choice.representedObject = Wish(kind, item)
            choice.image = NSImage(systemSymbolName: Self.symbol([.text: .text, .number: .number, .word: .word, .object: .object, .list: .list][kind] ?? .text), accessibilityDescription: nil)
        }
    }

    /// The first item of a pull-down button is what the button shows.
    private func fillAdder(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").image = NSImage(systemSymbolName: "plus", accessibilityDescription: text("Add Entry"))
        addKinds(to: menu, at: item(at: view.selectedRow))
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === adder.menu { return fillAdder(menu) }
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector) { menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self }
        clicked = item(at: view.clickedRow)
        if let clicked {
            if mayEdit(clicked) { add(isOn(clicked.entry) == nil ? text("Edit Value") : text("Switch On or Off"), #selector(editClicked(_:))) }
            if mayRearrange {
                if tree.name(clicked.entry) != nil { add(text("Rename"), #selector(renameClicked(_:))) }
                let kinds = NSMenu()
                addKinds(to: kinds, at: clicked)
                if search.isEmpty, !kinds.items.isEmpty { menu.addItem(withTitle: text("Add Entry"), action: nil, keyEquivalent: "").submenu = kinds }
                add(text("Delete Entry"), #selector(deleteClicked(_:)))
            }
            if !menu.items.isEmpty { menu.addItem(.separator()) }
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
    var onCopy: (() -> Void)?, onReturn: (() -> Void)?, onDelete: (() -> Void)?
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
    override func keyDown(with event: NSEvent) { if [36, 76].contains(event.keyCode) { onReturn?() } else if [51, 117].contains(event.keyCode) { onDelete?() } else { super.keyDown(with: event) } }
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if let field = responder as? NSTextField, !field.isEditable { return false }
        return super.validateProposedFirstResponder(responder, for: event)
    }
}

/// A cell with a sign for the kind before the name, or a box to check in place of a value.
final class TreeCell: CellView {
    let icon = NSImageView(), check = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    var iconWidth: CGFloat = 0 { didSet { needsLayout = true } }

    override init(_ id: NSUserInterfaceItemIdentifier) {
        super.init(id)
        icon.contentTintColor = .tertiaryLabelColor
        check.isHidden = true
        addSubview(icon)
        addSubview(check)
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 0, y: 0, width: iconWidth, height: bounds.height)
        if iconWidth > 0 { field.frame.origin.x = iconWidth + 5; field.frame.size.width = max(0, bounds.width - iconWidth - 5) }
        check.frame = NSRect(x: 2, y: 0, width: min(check.intrinsicContentSize.width + 4, bounds.width), height: bounds.height)
    }
}
