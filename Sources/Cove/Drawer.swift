import AppKit
import CoveCore

/// The drawer at the bottom of the window: renaming many files, what takes up space, the history, and comparing two folders.
final class DrawerViewController: NSViewController {
    enum Tool: CaseIterable {
        case rename, sizes, history, compare
        var title: String {
            switch self {
            case .rename: text("Rename")
            case .sizes: text("Folder Sizes")
            case .history: text("History")
            case .compare: text("Compare")
            }
        }
        var isOn: Bool {
            switch self {
            case .rename, .sizes: true
            case .history: Settings.keepsHistory
            case .compare: Settings.shows(Settings.compare)
            }
        }
    }

    var onClose: (() -> Void)?
    let rename = RenamePanel()
    let sizes = SizesPanel()
    let compare = ComparePanel()
    private let history = HistoryPanel()
    private let tools = NSSegmentedControl()

    var tool = Tool.rename { didSet { showTool() } }

    override func loadView() {
        view = NSView()
        tools.target = self
        tools.action = #selector(toolChosen(_:))
        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: text("Close"))!, target: self, action: #selector(closePressed(_:)))
        close.isBordered = false
        close.toolTip = text("Close")
        for part in [tools, close, rename, sizes, history, compare] as [NSView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        NSLayoutConstraint.activate([
            tools.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            tools.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            close.centerYAnchor.constraint(equalTo: tools.centerYAnchor),
            close.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
        ])
        for panel in [rename, sizes, history, compare] as [NSView] {
            NSLayoutConstraint.activate([
                panel.topAnchor.constraint(equalTo: tools.bottomAnchor, constant: 8),
                panel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
                panel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
                panel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
            ])
        }
        showTool()
    }

    private func showTool() {
        guard isViewLoaded else { return }
        guard tool.isOn else { tool = .rename; return }
        let all = Tool.allCases.filter(\.isOn)
        tools.segmentCount = all.count
        for (index, one) in all.enumerated() { tools.setLabel(one.title, forSegment: index) }
        history.isHidden = tool != .history
        compare.isHidden = tool != .compare
        if tool != .compare { compare.stop() }
        tools.selectedSegment = all.firstIndex(of: tool) ?? 0
        rename.isHidden = tool != .rename
        sizes.isHidden = tool != .sizes
        if tool != .sizes { sizes.stop() } else { sizes.start() }
    }

    /// The history was switched on or off.
    func adoptSettings() { showTool() }

    @objc private func toolChosen(_ sender: Any?) {
        let all = Tool.allCases.filter(\.isOn)
        tool = all.indices.contains(tools.selectedSegment) ? all[tools.selectedSegment] : .rename
    }
    @objc private func closePressed(_ sender: Any?) { onClose?() }
}

func makeTable(_ columns: [(String, String, CGFloat)], owner: NSTableViewDataSource & NSTableViewDelegate) -> (NSTableView, NSScrollView) {
    let table = NSTableView(), scroll = NSScrollView()
    for (id, title, width) in columns {
        let column = NSTableColumn(identifier: .init(id))
        column.title = title
        column.width = width
        table.addTableColumn(column)
    }
    table.style = .inset
    table.rowHeight = 20
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    table.usesAlternatingRowBackgroundColors = true
    table.dataSource = owner
    table.delegate = owner
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.translatesAutoresizingMaskIntoConstraints = false
    return (table, scroll)
}

func makeCell(_ table: NSTableView, _ id: String) -> NSTextField {
    if let old = table.makeView(withIdentifier: .init(id), owner: nil) as? NSTextField { return old }
    let label = NSTextField(labelWithString: "")
    label.identifier = .init(id)
    label.lineBreakMode = .byTruncatingMiddle
    return label
}

/// Shows old and new names side by side before anything changes.
final class RenamePanel: NSView, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    var onRename: (([(url: URL, name: String)]) -> Void)?

    private let kind = NSPopUpButton()
    private let labels = [NSTextField(labelWithString: ""), NSTextField(labelWithString: "")]
    let fields = [NSTextField(), NSTextField()]
    let button = NSButton()
    private let hint = NSTextField(wrappingLabelWithString: text("Select the files you want to rename."))
    private var table = NSTableView()
    private var scroll = NSScrollView()

    private var items: [FileItem] = []
    /// What is in the folder and stays as it is, with the path.
    private var others: Set<String> = []
    private(set) var newNames: [String] = []
    private var bad: Set<Int> = []

    init() {
        super.init(frame: .zero)
        (table, scroll) = makeTable([("old", text("Now"), 260), ("new", text("New Name"), 260)], owner: self)
        table.selectionHighlightStyle = .none
        kind.addItems(withTitles: [text("Replace Text"), text("Add Text"), text("Name and Number")])
        kind.target = self
        kind.action = #selector(kindChosen(_:))
        button.bezelStyle = .push
        button.bezelColor = .controlAccentColor
        button.target = self
        button.action = #selector(renamePressed(_:))
        for field in fields { field.delegate = self }
        hint.textColor = .secondaryLabelColor

        let grid = NSGridView(views: [[NSTextField(labelWithString: text("Change")), kind], [labels[0], fields[0]], [labels[1], fields[1]], [NSView(), button]])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 8
        grid.rowAlignment = .firstBaseline
        grid.cell(for: button)?.xPlacement = .trailing
        grid.translatesAutoresizingMaskIntoConstraints = false
        hint.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        addSubview(scroll)
        addSubview(hint)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: topAnchor), grid.leadingAnchor.constraint(equalTo: leadingAnchor),
            fields[0].widthAnchor.constraint(equalToConstant: 180),
            scroll.leadingAnchor.constraint(equalTo: grid.trailingAnchor, constant: 18), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            hint.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), hint.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
        kindChosen(nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ selected: [FileItem], in all: [FileItem]) {
        items = selected
        let chosen = Set(selected.map(\.url))
        others = Set(all.filter { !chosen.contains($0.url) }.map { Self.place($0, Self.realName($0)) })
        update()
    }

    /// The name on disk, which is what gets changed. The list may hide endings.
    private static func realName(_ item: FileItem) -> String { item.url.lastPathComponent.replacing(":", with: "/") }
    /// Found files can be in many folders. The same name is only a problem in the same one.
    private static func place(_ item: FileItem, _ name: String) -> String { (item.url.deletingLastPathComponent().path + "\0" + name).lowercased() }

    @objc private func kindChosen(_ sender: Any?) {
        let titles = [("Find", "Replace With"), ("Before Name", "After Name"), ("Name", "Start At")][kind.indexOfSelectedItem]
        labels[0].stringValue = text(titles.0)
        labels[1].stringValue = text(titles.1)
        fields[0].stringValue = ""
        fields[1].stringValue = kind.indexOfSelectedItem == 2 ? "1" : ""
        update()
    }

    func controlTextDidChange(_ notification: Notification) { update() }

    /// Return renames only from these fields. As the window's default button it could also react to a rename in the list.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(NSResponder.insertNewline(_:)) else { return false }
        if button.isEnabled { renamePressed(nil) } else { NSSound.beep() }
        return true
    }

    private func update() {
        let first = fields[0].stringValue, second = fields[1].stringValue
        let rule: BatchRename = switch kind.indexOfSelectedItem {
        case 0: .replace(first, with: second)
        case 1: .add(before: first, after: second)
        default: .number(name: first, start: Int(second) ?? 1)
        }
        let names = items.map(Self.realName)
        // Numbering with an empty name would throw all names away. Wait until there is one.
        let isWaiting = kind.indexOfSelectedItem == 2 && first.isEmpty
        newNames = isWaiting ? names : rule.newNames(for: items.map { (Self.realName($0), $0.isFolder) })
        let places = zip(items, newNames).map(Self.place), counts = Dictionary(places.map { ($0, 1) }, uniquingKeysWith: +)
        bad = Set(newNames.indices.filter {
            counts[places[$0]]! > 1 || others.contains(places[$0]) || newNames[$0].isEmpty || newNames[$0].contains(":")
        })
        let changed = zip(names, newNames).filter { $0 != $1 }.count
        button.title = changed == 1 ? text("Rename 1 Item") : text("Rename %lld Items", Int64(changed))
        button.isEnabled = changed > 0 && bad.isEmpty
        hint.isHidden = !items.isEmpty
        table.reloadData()
    }

    @objc private func renamePressed(_ sender: Any?) {
        let changes = zip(items, newNames).filter { Self.realName($0) != $1 }.map { (url: $0.url, name: $1) }
        if !changes.isEmpty, bad.isEmpty { onRename?(changes) }
    }

    func focus() { window?.makeFirstResponder(fields[0]) }

    func numberOfRows(in table: NSTableView) -> Int { items.count }

    func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let id = column?.identifier.rawValue else { return nil }
        let cell = makeCell(table, id), old = Self.realName(items[row])
        cell.stringValue = id == "old" ? old : newNames[row]
        cell.textColor = id == "old" || newNames[row] == old ? .secondaryLabelColor : bad.contains(row) ? .systemRed : .labelColor
        cell.toolTip = id == "new" && bad.contains(row) ? text("That name is already taken.") : nil
        return cell
    }
}

/// What takes up space in this folder, largest first. Measured in the background while it is open.
final class SizesPanel: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private struct Row { let item: FileItem; var size: Int64?; var unreadable = 0 }

    var onOpen: ((URL) -> Void)?
    private var table = NSTableView()
    private var scroll = NSScrollView()
    private let summary = NSTextField(labelWithString: "")
    private var folder: URL?
    private var rows: [Row] = []
    private var items: [FileItem] = []
    private var cancellation: FileOperations.Cancellation?
    private var isActive = false
    private var needsSort = false

    init() {
        super.init(frame: .zero)
        (table, scroll) = makeTable([("name", text("Name"), 260), ("bar", "", 260), ("size", text("Size"), 90)], owner: self)
        table.headerView = nil
        table.target = self
        table.doubleAction = #selector(doubleClicked(_:))
        summary.textColor = .secondaryLabelColor
        summary.font = .systemFont(ofSize: 11)
        summary.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        addSubview(summary)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor), scroll.bottomAnchor.constraint(equalTo: summary.topAnchor, constant: -6),
            summary.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4), summary.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Total of everything measured so far, and whether all of it is measured.
    var total: (bytes: Int64, isComplete: Bool) { (rows.reduce(0) { $0 + ($1.size ?? 0) }, rows.allSatisfy { $0.size != nil }) }

    func show(_ items: [FileItem], in folder: URL) {
        guard folder != self.folder || items != self.items else { return }
        self.folder = folder
        self.items = items
        if isActive { start() }
    }

    func stop() {
        isActive = false
        cancellation?.cancel()
    }

    func start() {
        isActive = true
        cancellation?.cancel()
        let stop = FileOperations.Cancellation()
        cancellation = stop
        rows = items.map { Row(item: $0, size: $0.isSymbolicLink ? 0 : $0.size) }
        sortRows()
        let open = rows.filter { $0.size == nil }.map(\.item.url)
        Task {
            await withTaskGroup(of: (URL, FolderSize?).self) { group in
                var waiting = open.makeIterator()
                func next() {
                    guard let url = waiting.next() else { return }
                    group.addTask { (url, await Background.run { FolderSize.measure(url, cancellation: stop) }) }
                }
                // A few at a time, so the disk stays responsive.
                for _ in 0..<4 { next() }
                for await (url, size) in group {
                    guard !stop.isCancelled else { break }
                    if let size, let row = rows.firstIndex(where: { $0.item.url == url }) {
                        rows[row].size = size.bytes
                        rows[row].unreadable = size.unreadable
                        sortSoon()
                    }
                    next()
                }
            }
        }
    }

    private func sortSoon() {
        guard !needsSort else { return }
        needsSort = true
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            needsSort = false
            sortRows()
        }
    }

    private func sortRows() {
        rows.sort { ($0.size ?? -1, $1.item.name) > ($1.size ?? -1, $0.item.name) }
        table.reloadData()
        let (bytes, isComplete) = total
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        let unreadable = rows.reduce(0) { $0 + $1.unreadable }
        var parts = [isComplete ? text("%@ in total", size) : text("%@ so far, still measuring …", size)]
        if unreadable > 0 { parts.append(text("%lld folders could not be read", Int64(unreadable))) }
        summary.stringValue = parts.joined(separator: ", ")
    }

    @objc private func doubleClicked(_ sender: Any?) {
        if rows.indices.contains(table.clickedRow), rows[table.clickedRow].item.isFolder { onOpen?(rows[table.clickedRow].item.url) }
    }

    func numberOfRows(in table: NSTableView) -> Int { rows.count }

    func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row index: Int) -> NSView? {
        guard let id = column?.identifier.rawValue else { return nil }
        let row = rows[index]
        if id == "bar" {
            let bar = table.makeView(withIdentifier: .init("bar"), owner: nil) as? SizeBar ?? SizeBar()
            bar.identifier = .init("bar")
            bar.part = CGFloat(row.size ?? 0) / CGFloat(max(1, rows.first?.size ?? 1))
            return bar
        }
        let cell = makeCell(table, id)
        cell.alignment = id == "size" ? .right : .natural
        cell.textColor = id == "size" ? .secondaryLabelColor : .labelColor
        cell.stringValue = id == "name" ? row.item.name : row.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "…"
        return cell
    }
}

private final class SizeBar: NSView {
    var part: CGFloat = 0 { didSet { needsDisplay = true } }

    override func draw(_ dirty: NSRect) {
        let track = NSRect(x: 0, y: bounds.midY - 3, width: bounds.width, height: 6)
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: track, xRadius: 3, yRadius: 3).fill()
        guard part > 0 else { return }
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: track.minY, width: max(6, track.width * part), height: 6), xRadius: 3, yRadius: 3).fill()
    }
}
