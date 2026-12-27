import AppKit
import CoveCore

extension FolderCompare.State {
    var title: String {
        switch self {
        case .onlyLeft: text("Only on the left")
        case .onlyRight: text("Only on the right")
        case .different: text("Different")
        case .unread: text("Not downloaded, so not compared")
        }
    }
    var symbol: String {
        switch self {
        case .onlyLeft, .onlyRight: "plus.circle.fill"
        case .different: "notequal.circle.fill"
        case .unread: "questionmark.circle.fill"
        }
    }
    var color: NSColor {
        switch self {
        case .onlyLeft, .onlyRight: .systemGreen
        case .different: .systemOrange
        case .unread: .systemGray
        }
    }
    var image: NSImage? { NSImage(systemSymbolName: symbol, accessibilityDescription: title)?.withSymbolConfiguration(.init(paletteColors: [.white, color])) }
}

/// In the drawer: what is different between the folders of the two panes.
final class ComparePanel: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    typealias Entry = FolderCompare.Entry
    /// Shows an entry in both panes.
    var onShow: ((Entry) -> Void)?
    /// Looks into two different files.
    var onOpen: ((Entry) -> Void)?
    var onCopy: ((_ entries: [Entry], _ toTheRight: Bool) -> Void)?
    var onSplit: (() -> Void)?
    /// There is a new result, or none any more.
    var onResult: ((FolderCompare?) -> Void)?

    private(set) var result: FolderCompare?
    private(set) var shown: [Entry] = []
    var isRunning: Bool { stopper != nil }
    let summary = NSTextField(labelWithString: ""), again = NSButton(), renew = NSButton(), toRight = NSButton(), toLeft = NSButton(), choice = NSSegmentedControl(), hint = NSTextField(wrappingLabelWithString: "")
    private(set) var table = NSTableView()
    private var scroll = NSScrollView()
    private let spinner = NSProgressIndicator()
    private var sides: (left: URL, right: URL)?, stopper: FileOperations.Cancellation?, took: Duration = .zero
    /// Something changed while the folders were being compared, perhaps where the comparison had been already.
    private var isStale = false
    var includesHidden = false

    private let sizes: ByteCountFormatter = { let new = ByteCountFormatter(); new.countStyle = .file; return new }()
    private let dates: DateFormatter = { let new = DateFormatter(); new.dateStyle = .short; new.timeStyle = .short; return new }()

    init() {
        super.init(frame: .zero)
        (table, scroll) = makeTable([("name", text("Name"), 330), ("left", text("Left"), 190), ("right", text("Right"), 190)], owner: self)
        table.allowsMultipleSelection = true
        table.target = self
        table.doubleAction = #selector(doubleClicked(_:))
        table.setAccessibilityLabel(text("Differences"))
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        choice.segmentCount = 4
        for (index, title) in [text("All"), text("Different"), text("Only Left"), text("Only Right")].enumerated() { choice.setLabel(title, forSegment: index) }
        choice.selectedSegment = 0
        choice.controlSize = .small
        choice.target = self
        choice.action = #selector(choiceChanged(_:))
        for (button, title, symbol, action) in [
            (toRight, text("Copy to the Right"), "arrow.right", #selector(copyRight(_:))), (toLeft, text("Copy to the Left"), "arrow.left", #selector(copyLeft(_:))), (again, text("Compare"), "", #selector(againPressed(_:))),
        ] {
            button.title = title
            if !symbol.isEmpty { button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil); button.imagePosition = button === toRight ? .imageTrailing : .imageLeading }
            button.bezelStyle = .push
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
            button.target = self
            button.action = action
        }
        renew.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: text("Compare Again"))
        renew.bezelStyle = .push
        renew.controlSize = .small
        renew.target = self
        renew.action = #selector(renewPressed(_:))
        summary.lineBreakMode = .byTruncatingTail
        summary.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        summary.setContentHuggingPriority(.init(1), for: .horizontal)
        summary.textColor = .secondaryLabelColor
        hint.alignment = .center
        hint.textColor = .secondaryLabelColor
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        let top = NSStackView(views: [choice, spinner, summary, toLeft, toRight, renew, again])
        top.spacing = 8
        for part in [top, scroll, hint] as [NSView] { part.translatesAutoresizingMaskIntoConstraints = false; addSubview(part) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: topAnchor), top.leadingAnchor.constraint(equalTo: leadingAnchor), top.trailingAnchor.constraint(equalTo: trailingAnchor), top.heightAnchor.constraint(equalToConstant: 22),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 6), scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            hint.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), hint.centerYAnchor.constraint(equalTo: scroll.centerYAnchor), hint.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.8),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(filesChanged), name: FileChanges.didFinish, object: nil)
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Comparing

    /// The folders of both panes, or nil with only one.
    func show(_ sides: (left: URL, right: URL)?) {
        self.sides = sides
        if sides == nil, result != nil || isRunning { stop() }
        update()
    }

    private var isSame: Bool { sides.map { $0.left.standardizedFileURL.path == $0.right.standardizedFileURL.path } ?? false }

    /// Compares what the panes show now.
    func start() {
        guard let sides, !isSame else { stop(); return }
        run(sides.left, sides.right)
    }

    private func run(_ left: URL, _ right: URL) {
        stopper?.cancel()
        let stop = FileOperations.Cancellation(), hidden = includesHidden, begin = ContinuousClock.now
        stopper = stop
        isStale = false
        if result?.left != left || result?.right != right { take(nil) }
        update()
        let (counts, more) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .bufferingNewest(1))
        Task { for await count in counts where stopper === stop { summary.stringValue = text("Comparing … %@ files", count.formatted()) } }
        Task {
            let new = await Background.run { FolderCompare(left, right, includeHidden: hidden, cancellation: stop, progress: { more.yield($0) }) }
            more.finish()
            guard stopper === stop else { return }
            stopper = nil
            took = begin.duration(to: .now)
            take(new)
            if isStale { filesChanged() }
        }
    }

    /// Forgets everything.
    func stop() {
        stopper?.cancel()
        stopper = nil
        take(nil)
    }

    private func take(_ new: FolderCompare?) {
        result = new
        fill()
        onResult?(new)
    }

    /// The same entries stay chosen, also in other rows. Nobody clicked them, so the panes stay where they are.
    private func fill() {
        let chosen = Set(selected.map(\.path))
        let state: FolderCompare.State? = [nil, .different, .onlyLeft, .onlyRight][max(0, choice.selectedSegment)]
        shown = (result?.entries ?? []).filter { state == nil || $0.state == state }
        isFilling = true
        table.reloadData()
        table.selectRowIndexes(IndexSet(shown.indices.filter { chosen.contains(shown[$0].path) }), byExtendingSelection: false)
        isFilling = false
        update()
    }
    private var isFilling = false

    /// Small folders are looked at again by themselves, large ones when the user wants it.
    @objc private func filesChanged() {
        guard !isRunning else { isStale = true; return }
        guard let result, took < .seconds(3), !isHiddenOrHasHiddenAncestor else { return }
        run(result.left, result.right)
    }

    private func update() {
        let isNew = result.map { result in sides.map { $0.left != result.left || $0.right != result.right } ?? true } ?? true
        again.title = isRunning ? text("Stop") : sides == nil ? text("Two Panes") : isNew ? text("Compare") : text("Compare Again")
        again.isEnabled = isRunning || sides == nil || !isSame
        // The panes went on to other folders, for example to those of an entry. The list can still be looked at again.
        renew.isHidden = result == nil || !isNew || isRunning
        renew.toolTip = result.map { text("Compare Again") + "\n" + places($0) }
        if isRunning { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        choice.isHidden = result == nil
        scroll.isHidden = result == nil
        for button in [toLeft, toRight] { button.isHidden = result == nil }
        toRight.isEnabled = !isRunning && selected.contains { $0.left != nil }
        toLeft.isEnabled = !isRunning && selected.contains { $0.right != nil }
        if let result {
            var parts = [text("%@ different", result.count(.different).formatted()), text("%@ only left", result.count(.onlyLeft).formatted()), text("%@ only right", result.count(.onlyRight).formatted()), text("%@ the same", result.same.formatted())]
            if result.count(.unread) > 0 { parts.append(text("%@ not downloaded", result.count(.unread).formatted())) }
            if result.refused > 0 { parts.append(text("%@ could not be read", result.refused.formatted())) }
            if !isRunning { summary.stringValue = parts.joined(separator: ", ") }
            summary.toolTip = places(result) + "\n" + parts.joined(separator: ", ")
            hint.stringValue = !shown.isEmpty ? "" : result.entries.isEmpty ? result.refused == 0 ? text("Both folders have the same contents.") : text("Not everything could be read.") : text("Nothing here fits")
        } else {
            if !isRunning { summary.stringValue = "" }
            hint.stringValue = isRunning ? "" : sides == nil ? text("With two panes, Cove compares the folders in them.") : isSame ? text("Both panes show the same folder. Open the other one in one of them.") : text("“Compare” shows what is new, missing or different.")
        }
    }

    private func places(_ result: FolderCompare) -> String { "\((result.left.path as NSString).abbreviatingWithTildeInPath)  ↔  \((result.right.path as NSString).abbreviatingWithTildeInPath)" }

    // MARK: Table

    private var selected: [Entry] { table.selectedRowIndexes.compactMap { shown.indices.contains($0) ? shown[$0] : nil } }
    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column, shown.indices.contains(row) else { return nil }
        let entry = shown[row]
        if column.identifier.rawValue == "name" {
            let cell = table.makeView(withIdentifier: .init("mark"), owner: nil) as? MarkCell ?? MarkCell()
            cell.icon.image = entry.state.image
            cell.toolTip = entry.state.title + ": " + entry.path
            let folder = (entry.path as NSString).deletingLastPathComponent, name = NSMutableAttributedString(string: folder.isEmpty ? "" : folder + "/", attributes: [.foregroundColor: NSColor.secondaryLabelColor])
            name.append(NSAttributedString(string: (entry.path as NSString).lastPathComponent + (entry.isFolder ? "/" : ""), attributes: [.foregroundColor: NSColor.labelColor]))
            name.addAttribute(.font, value: NSFont.systemFont(ofSize: 13), range: NSRange(location: 0, length: name.length))
            cell.field.attributedStringValue = name
            return cell
        }
        let isLeft = column.identifier.rawValue == "left", side = isLeft ? entry.left : entry.right, other = isLeft ? entry.right : entry.left
        let cell = makeCell(table, column.identifier.rawValue)
        cell.stringValue = side.map { (entry.isFolder ? "" : sizes.string(fromByteCount: $0.size) + "   ") + dates.string(from: $0.modified) } ?? "–"
        // The newer one stands out.
        cell.textColor = side != nil && other.map { side!.modified > $0.modified } == true ? .labelColor : .secondaryLabelColor
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        update()
        if !isFilling, !isRunning, table.selectedRowIndexes.count == 1, let entry = selected.first { onShow?(entry) }
    }

    @objc private func doubleClicked(_ sender: Any?) {
        guard shown.indices.contains(table.clickedRow) else { return }
        open(shown[table.clickedRow])
    }
    private func open(_ entry: Entry) { if !entry.isFolder, entry.left != nil, entry.right != nil { onOpen?(entry) } }

    @objc private func choiceChanged(_ sender: Any?) { fill() }
    @objc private func againPressed(_ sender: Any?) {
        if isRunning { stopper?.cancel(); stopper = nil; update() } else if sides == nil { onSplit?() } else { start() }
    }
    @objc private func renewPressed(_ sender: Any?) { if let result { run(result.left, result.right) } }
    @objc private func copyRight(_ sender: Any?) { onCopy?(selected.filter { $0.left != nil }, true) }
    @objc private func copyLeft(_ sender: Any?) { onCopy?(selected.filter { $0.right != nil }, false) }
    @objc private func openClicked(_ sender: Any?) { selected.first.map(open) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = table.clickedRow
        guard shown.indices.contains(row) else { return }
        if !table.selectedRowIndexes.contains(row) { table.selectRowIndexes([row], byExtendingSelection: false) }
        func add(_ title: String, _ action: Selector) { menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self }
        if selected.count == 1, let one = selected.first, !one.isFolder, one.left != nil, one.right != nil { add(text("Compare Files"), #selector(openClicked(_:))) }
        if toRight.isEnabled { add(text("Copy to the Right"), #selector(copyRight(_:))) }
        if toLeft.isEnabled { add(text("Copy to the Left"), #selector(copyLeft(_:))) }
    }
}

/// A sign and a text.
private final class MarkCell: NSTableCellView {
    let icon = NSImageView(), field = NSTextField(labelWithString: "")
    init() {
        super.init(frame: .zero)
        identifier = .init("mark")
        field.lineBreakMode = .byTruncatingHead
        addSubview(icon)
        addSubview(field)
        textField = field
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }
    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 0, y: (bounds.height - 15) / 2, width: 15, height: 15)
        field.frame = NSRect(x: 21, y: (bounds.height - 16) / 2, width: max(0, bounds.width - 21), height: 16)
    }
}
