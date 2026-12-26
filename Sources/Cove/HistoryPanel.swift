import AppKit
import CoveCore

/// What Cove changed since it was opened, newest first. Every entry can be undone and redone on its own.
final class HistoryPanel: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let hint = NSTextField(labelWithString: text("Nothing has been changed yet."))
    private var entries: [FileChanges.Operation] = []
    private let times: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter
    }()

    init() {
        super.init(frame: .zero)
        for (id, width) in [("time", 60.0), ("name", 140), ("detail", 420), ("undo", 110)] {
            let column = NSTableColumn(identifier: .init(id))
            column.width = width
            if id == "undo" || id == "time" { column.maxWidth = width; column.minWidth = width }
            table.addTableColumn(column)
        }
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 26
        table.selectionHighlightStyle = .none
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        hint.textColor = .secondaryLabelColor
        for part in [scroll, hint] as [NSView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            addSubview(part)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            hint.centerXAnchor.constraint(equalTo: centerXAnchor), hint.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: FileChanges.historyChanged, object: nil)
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func refresh() {
        entries = FileChanges.shared.history.reversed()
        hint.isHidden = !entries.isEmpty
        table.reloadData()
    }

    @objc private func pressed(_ sender: NSButton) {
        let row = table.row(for: sender)
        if entries.indices.contains(row) { FileChanges.shared.toggle(entries[row], window: window) }
    }

    func numberOfRows(in table: NSTableView) -> Int { entries.count }

    func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let entry = entries[row]
        if column?.identifier.rawValue == "undo" {
            let button = NSButton(title: entry.isUndone ? text("Redo") : text("Undo"), target: self, action: #selector(pressed(_:)))
            button.controlSize = .small
            return button
        }
        let cell = NSTableCellView(), label = NSTextField(labelWithString: "")
        label.stringValue = switch column?.identifier.rawValue {
        case "time": times.string(from: entry.date)
        case "name": entry.name
        default: entry.detail
        }
        label.textColor = entry.isUndone ? .tertiaryLabelColor : column?.identifier.rawValue == "name" ? .labelColor : .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor), label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}
