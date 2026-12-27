import AppKit
import CoveCore

/// All windows with two files beside each other.
final class CompareWindows {
    static let shared = CompareWindows()
    private(set) var open: [CompareWindowController] = []

    /// Texts are shown line by line. About all others there is only one thing to say.
    func show(_ left: URL, _ right: URL, beside other: NSWindow?) async {
        if let known = open.first(where: { $0.left == left && $0.right == right }) { known.window?.makeKeyAndOrderFront(nil); return }
        guard let texts = await CompareWindowController.read(left, right) else {
            let isSame = await Background.run { FileManager.default.contentsEqual(atPath: left.path, andPath: right.path) }
            let alert = NSAlert()
            alert.messageText = isSame ? text("The files are the same.") : text("The files are different.")
            alert.informativeText = text("Only texts can be compared line by line.")
            if let other { await alert.beginSheetModal(for: other) } else { alert.runModal() }
            return
        }
        let controller = CompareWindowController(left, right, texts)
        controller.onClose = { [weak self, weak controller] in self?.open.removeAll { $0 === controller } }
        if let other = open.last?.window ?? other { controller.window?.setFrameTopLeftPoint(NSPoint(x: other.frame.minX + 40, y: other.frame.maxY - 40)) } else { controller.window?.center() }
        open.append(controller)
        controller.window?.makeKeyAndOrderFront(nil)
    }
}

/// Two texts beside each other. Lines that belong together have the same height.
final class CompareWindowController: ScaledWindowController, NSWindowDelegate, NSToolbarDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private static let steps = NSToolbarItem.Identifier("steps"), only = NSToolbarItem.Identifier("only")
    let left: URL, right: URL
    var onClose: (() -> Void)?
    private(set) var lines: LineCompare
    /// The files differ in something that no line shows.
    private(set) var differsUnseen: Bool
    /// Rows of "lines". Nil where some are left out.
    private(set) var rows: [Int?] = []
    let table = CompareTable(), stepper = NSSegmentedControl(), onlyButton = NSButton(checkboxWithTitle: text("Only Differences"), target: nil, action: nil)
    private var stamps: [TextFile.Stamp?]
    private var size: CGFloat = (12 * Scale.factor).rounded()

    nonisolated struct Texts: Sendable { let lines: LineCompare, differsUnseen: Bool, stamps: [TextFile.Stamp?] }

    /// Nil if one of them is no text.
    static func read(_ left: URL, _ right: URL) async -> Texts? {
        await Background.run {
            let stamps = [TextFile.Stamp(left), TextFile.Stamp(right)]
            guard let a = TextEditors.read(left), let b = TextEditors.read(right) else { return nil }
            let lines = LineCompare(a.text, b.text)
            return Texts(lines: lines, differsUnseen: lines.changes.isEmpty && !FileManager.default.contentsEqual(atPath: left.path, andPath: right.path), stamps: stamps)
        }
    }

    init(_ left: URL, _ right: URL, _ texts: Texts) {
        (self.left, self.right, lines, differsUnseen, stamps) = (left, right, texts.lines, texts.differsUnseen, texts.stamps)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        super.init(window: window)
        window.title = left.lastPathComponent == right.lastPathComponent ? left.lastPathComponent : "\(left.lastPathComponent) ↔ \(right.lastPathComponent)"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 520, height: 260)
        window.tabbingMode = .disallowed
        window.delegate = self

        func place(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }
        for (id, title, width) in [("leftNumber", "", 44), ("left", place(left), 470), ("rightNumber", "", 44), ("right", place(right), 470)] as [(String, String, CGFloat)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.headerToolTip = title
            column.headerCell.lineBreakMode = .byTruncatingHead
            column.width = width
            column.minWidth = id.hasSuffix("Number") ? 30 : 120
            column.resizingMask = id.hasSuffix("Number") ? [] : [.autoresizingMask, .userResizingMask]
            table.addTableColumn(column)
        }
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.style = .plain
        table.intercellSpacing = .zero
        table.allowsColumnReordering = false
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked(_:))
        table.onCopy = { [weak self] in self.map { $0.copy(isLeft: $0.table.lastColumn < 2) } }
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        window.contentView = scroll

        stepper.segmentCount = 2
        stepper.trackingMode = .momentary
        for (index, (symbol, title)) in [("chevron.up", text("Previous Difference")), ("chevron.down", text("Next Difference"))].enumerated() {
            stepper.setImage(NSImage(systemSymbolName: symbol, accessibilityDescription: title), forSegment: index)
            stepper.setToolTip(title, forSegment: index)
        }
        stepper.target = self
        stepper.action = #selector(stepped(_:))
        onlyButton.target = self
        onlyButton.action = #selector(onlyChanged(_:))
        let toolbar = NSToolbar(identifier: "compare")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        NotificationCenter.default.addObserver(self, selector: #selector(scaled), name: Scale.changed, object: nil)
        fill()
        if let first = lines.changes.first { go(to: first) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func windowWillClose(_ notification: Notification) { onClose?() }

    /// One of the files may have been changed in the meantime.
    func windowDidBecomeKey(_ notification: Notification) {
        let left = left, right = right, old = stamps
        Task {
            guard await Background.run({ [TextFile.Stamp(left), TextFile.Stamp(right)] }) != old, let new = await Self.read(left, right) else { return }
            (lines, differsUnseen, stamps) = (new.lines, new.differsUnseen, new.stamps)
            fill()
        }
    }

    private func fill() {
        let isOnly = onlyButton.state == .on && !lines.changes.isEmpty
        rows = isOnly ? lines.around() : lines.rows.indices.map { $0 }
        onlyButton.isEnabled = !lines.changes.isEmpty
        stepper.isEnabled = !lines.changes.isEmpty
        window?.subtitle = differsUnseen ? text("Only line endings or encoding are different.") : lines.changes.isEmpty ? text("The files are the same.") : lines.changes.count == 1 ? text("1 difference") : text("%@ differences", lines.changes.count.formatted())
        table.rowHeight = (size * 1.45).rounded()
        table.reloadData()
    }

    @objc private func scaled() {
        let new = (12 * Scale.factor).rounded()
        guard new != size else { return }
        size = new
        let top = table.row(at: NSPoint(x: 1, y: table.visibleRect.minY + 1))
        table.rowHeight = (size * 1.45).rounded()
        for column in table.tableColumns where column.identifier.rawValue.hasSuffix("Number") { column.width = (44 * size / 12).rounded() }
        table.reloadData()
        table.layoutSubtreeIfNeeded()
        if top > 0 { table.scroll(NSPoint(x: 0, y: table.rect(ofRow: top).minY)) }
        table.sizeLastColumnToFit()
    }

    // MARK: From difference to difference

    @objc private func stepped(_ sender: Any?) { step(stepper.selectedSegment == 0 ? -1 : 1) }
    @objc private func onlyChanged(_ sender: Any?) {
        let chosen = rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil
        fill()
        if let chosen { go(to: chosen) }
    }

    /// Goes round at the end.
    func step(_ by: Int) {
        guard !lines.changes.isEmpty else { return NSSound.beep() }
        let now = rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] ?? -1 : -1
        let next = by > 0 ? lines.changes.first { $0 > now } ?? lines.changes[0] : lines.changes.last { $0 < now } ?? lines.changes[lines.changes.count - 1]
        go(to: next)
    }

    private func go(to row: Int) {
        guard let place = rows.firstIndex(of: row) else { return }
        table.selectRowIndexes([place], byExtendingSelection: false)
        // With some lines before and after it.
        table.scrollRowToVisible(max(0, place - 6))
        table.scrollRowToVisible(min(rows.count - 1, place + 6))
        table.scrollRowToVisible(place)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column else { return nil }
        let id = column.identifier.rawValue, isLeft = id.hasPrefix("left"), isNumber = id.hasSuffix("Number")
        let cell = table.makeView(withIdentifier: column.identifier, owner: nil) as? LineCell ?? LineCell(column.identifier)
        cell.font = .monospacedSystemFont(ofSize: isNumber ? (size * 0.85).rounded() : size, weight: .regular)
        cell.isNumber = isNumber
        cell.mark = nil
        cell.toolTip = nil
        guard let place = rows[row] else {
            cell.show(isNumber ? "" : "⋯", .clear)
            return cell
        }
        let line = lines.rows[place], number = isLeft ? line.left : line.right
        let color: NSColor = switch line.state {
        case .same: .clear
        case .changed: .systemOrange.withAlphaComponent(0.16)
        case .onlyLeft: isLeft ? .systemRed.withAlphaComponent(0.18) : .quaternaryLabelColor.withAlphaComponent(0.05)
        case .onlyRight: isLeft ? .quaternaryLabelColor.withAlphaComponent(0.05) : .systemGreen.withAlphaComponent(0.18)
        }
        guard let number else { cell.show("", color); return cell }
        guard !isNumber else { cell.show(String(number + 1), color); return cell }
        let words = isLeft ? lines.left[number] : lines.right[number]
        cell.toolTip = words.count > 60 ? String(words.prefix(2000)) : nil
        if line.state == .changed, words.utf16.count < 2000, let a = line.left, let b = line.right {
            let places = LineCompare.difference(lines.left[a], lines.right[b])
            cell.mark = isLeft ? places.left : places.right
        }
        cell.show(words.utf16.count > 4000 ? String(words.prefix(4000)) + "…" : words, color)
        return cell
    }

    /// Opens the file at this line.
    @objc private func doubleClicked(_ sender: Any?) { edit(row: table.clickedRow, isLeft: table.clickedColumn < 2) }
    @objc private func editLeft(_ sender: Any?) { edit(row: table.clickedRow, isLeft: true) }
    @objc private func editRight(_ sender: Any?) { edit(row: table.clickedRow, isLeft: false) }
    func edit(row: Int, isLeft: Bool) {
        guard rows.indices.contains(row), let place = rows[row] else { return }
        let url = isLeft ? left : right, line = lines.rows[...place].reversed().lazy.compactMap { isLeft ? $0.left : $0.right }.first ?? 0
        Task {
            guard await TextEditors.shared.show(url, beside: window) else { return NSSound.beep() }
            TextEditors.shared.open.first { $0.url == url }?.look(for: "", inLine: line + 1)
        }
    }

    private func copy(isLeft: Bool) {
        let words = table.selectedRowIndexes.compactMap { rows[$0] }.compactMap { place in isLeft ? lines.rows[place].left.map { lines.left[$0] } : lines.rows[place].right.map { lines.right[$0] } }
        guard !words.isEmpty else { return NSSound.beep() }
        NSPasteboard.forFiles.clearContents()
        NSPasteboard.forFiles.setString(words.joined(separator: "\n"), forType: .string)
    }
    @objc private func copyLeft(_ sender: Any?) { copy(isLeft: true) }
    @objc private func copyRight(_ sender: Any?) { copy(isLeft: false) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard rows.indices.contains(table.clickedRow) else { return }
        if !table.selectedRowIndexes.contains(table.clickedRow) { table.selectRowIndexes([table.clickedRow], byExtendingSelection: false) }
        for (title, action) in [(text("Copy Lines on the Left"), #selector(copyLeft(_:))), (text("Copy Lines on the Right"), #selector(copyRight(_:))), ("", nil), (text("Edit the Left File"), #selector(editLeft(_:))), (text("Edit the Right File"), #selector(editRight(_:)))] as [(String, Selector?)] {
            if let action { menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self } else { menu.addItem(.separator()) }
        }
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, Self.only, Self.steps, ScaleControl.item] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == ScaleControl.item { return ScaleControl.toolbarItem() }
        let item = NSToolbarItem(itemIdentifier: id)
        item.view = id == Self.steps ? stepper : onlyButton
        item.label = id == Self.steps ? text("Differences") : text("Only Differences")
        return item
    }
}

/// Remembers which side was clicked last, for ⌘C.
final class CompareTable: NSTableView {
    var onCopy: (() -> Void)?
    private(set) var lastColumn = 0
    override func mouseDown(with event: NSEvent) { lastColumn = column(at: convert(event.locationInWindow, from: nil)); super.mouseDown(with: event) }
    @objc func copy(_ sender: Any?) { onCopy?() }
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool { item.action == #selector(copy(_:)) ? selectedRow >= 0 : super.validateUserInterfaceItem(item) }
}

/// One line, or its number, on a color that tells what happened to it.
private final class LineCell: NSView {
    private let field = NSTextField(labelWithString: "")
    private var color = NSColor.clear
    var font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), isNumber = false
    /// The part that is different.
    var mark: NSRange?

    init(_ id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        addSubview(field)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ words: String, _ color: NSColor) {
        self.color = color
        let whole = NSMutableAttributedString(string: words, attributes: [.font: font, .foregroundColor: isNumber || words == "⋯" ? NSColor.tertiaryLabelColor : .labelColor])
        if let mark, NSMaxRange(mark) <= whole.length { whole.addAttribute(.backgroundColor, value: NSColor.systemOrange.withAlphaComponent(0.45), range: mark) }
        if isNumber {
            field.font = font
            field.textColor = .tertiaryLabelColor
            field.alignment = .right
            field.stringValue = words
        } else { field.attributedStringValue = whole }
        field.lineBreakMode = .byTruncatingTail
        needsDisplay = true
        needsLayout = true
    }

    override func draw(_ dirtyRect: NSRect) { color.setFill(); bounds.fill(using: .sourceOver) }
    override func layout() {
        super.layout()
        let height = min(bounds.height, field.intrinsicContentSize.height)
        field.frame = NSRect(x: isNumber ? 0 : 6, y: ((bounds.height - height) / 2).rounded(), width: max(0, bounds.width - (isNumber ? 6 : 8)), height: height)
    }
}
