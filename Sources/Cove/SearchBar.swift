import AppKit
import CoveCore

/// Where and for what to search. It is there while searching, above the files.
final class SearchBar: NSView {
    let scope = NSSegmentedControl(), inside = NSButton(checkboxWithTitle: text("Inside Files"), target: nil, action: nil)
    let kind = NSPopUpButton(), age = NSPopUpButton(), size = NSPopUpButton(), save = NSButton(), close = NSButton()
    var onChange: (() -> Void)?, onSave: (() -> Void)?, onClose: (() -> Void)?
    private var height: NSLayoutConstraint?
    private static let rowHeight: CGFloat = 28

    var rules: SearchRules {
        get {
            func chosen<T>(_ button: NSPopUpButton, _ all: [T]) -> T? { button.indexOfSelectedItem > 0 ? all[button.indexOfSelectedItem - 1] : nil }
            return SearchRules(kind: chosen(kind, SearchRules.Kind.allCases), age: chosen(age, SearchRules.Age.allCases), size: chosen(size, SearchRules.Size.allCases))
        }
        set {
            kind.selectItem(at: newValue.kind.flatMap(SearchRules.Kind.allCases.firstIndex).map { $0 + 1 } ?? 0)
            age.selectItem(at: newValue.age.flatMap(SearchRules.Age.allCases.firstIndex).map { $0 + 1 } ?? 0)
            size.selectItem(at: newValue.size.flatMap(SearchRules.Size.allCases.firstIndex).map { $0 + 1 } ?? 0)
            showChosen()
        }
    }

    /// Without something to search for there is nothing to keep.
    var canSave = false { didSet { save.isEnabled = canSave } }

    /// Reading files there takes a download.
    var isOnDrive = false { didSet { explainInside() } }
    private func explainInside() {
        inside.toolTip = text("Also finds files with these words written in them") + (isOnDrive ? "\n" + text("On a cloud drive, the files are downloaded for this.") : "")
    }

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        scope.segmentCount = 2
        scope.setLabel(text("This Folder"), forSegment: 0)
        scope.setLabel(text("Subfolders Too"), forSegment: 1)
        scope.selectedSegment = 0
        for (button, titles) in [
            (kind, [text("Any Kind")] + SearchRules.Kind.allCases.map(\.title)),
            (age, [text("Any Date")] + SearchRules.Age.allCases.map(\.title)),
            (size, [text("Any Size")] + SearchRules.Size.allCases.map(\.title)),
        ] {
            button.addItems(withTitles: titles)
            button.target = self
            button.action = #selector(ruleChosen(_:))
        }
        kind.setAccessibilityLabel(text("Kind"))
        age.setAccessibilityLabel(text("Date Modified"))
        size.setAccessibilityLabel(text("Size"))
        explainInside()
        save.title = text("Save…")
        save.bezelStyle = .push
        save.toolTip = text("Keeps this search in the sidebar")
        save.target = self
        save.action = #selector(savePressed(_:))
        save.isEnabled = false
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: text("End Search"))
        close.isBordered = false
        close.toolTip = text("End Search")
        close.target = self
        close.action = #selector(closePressed(_:))
        for part in [scope, inside, kind, age, size, save, close] as [NSControl] {
            part.controlSize = .small
            part.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
            addSubview(part)
        }
        translatesAutoresizingMaskIntoConstraints = false
        height = heightAnchor.constraint(equalToConstant: Self.rowHeight + 4)
        height?.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Side by side, and in as many rows as it takes in a narrow pane.
    override func layout() {
        super.layout()
        let left: CGFloat = 12, right = bounds.width - 12, gap: CGFloat = 8
        close.frame = NSRect(x: right - 16, y: 8, width: 16, height: 16)
        var x = left, y: CGFloat = 2
        for part in [scope, inside, kind, age, size, save] as [NSControl] {
            let wanted = part.fittingSize, end = y == 2 ? right - 24 : right
            if x > left, x + wanted.width > end { x = left; y += Self.rowHeight }
            part.frame = NSRect(x: x, y: y + ((Self.rowHeight - wanted.height) / 2).rounded(), width: min(wanted.width, end - x), height: wanted.height)
            x += wanted.width + gap
        }
        let needed = y + Self.rowHeight + 2
        if bounds.width > 100, height?.constant != needed { height?.constant = needed }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }

    /// What is set stands out a little.
    private func showChosen() {
        for button in [kind, age, size] {
            button.wantsLayer = true
            button.layer?.cornerRadius = 5
            button.layer?.borderColor = NSColor.controlAccentColor.cgColor
            button.layer?.borderWidth = button.indexOfSelectedItem > 0 ? 1.5 : 0
        }
        needsLayout = true
    }

    @objc private func ruleChosen(_ sender: Any?) { showChosen(); onChange?() }
    @objc private func savePressed(_ sender: Any?) { onSave?() }
    @objc private func closePressed(_ sender: Any?) { onClose?() }
}

extension SearchRules.Kind {
    var title: String {
        switch self {
        case .folder: Cove.text("Folders")
        case .text: Cove.text("Text and Code")
        case .document: Cove.text("Documents")
        case .picture: Cove.text("Pictures")
        case .video: Cove.text("Videos")
        case .audio: Cove.text("Music and Sounds")
        case .archive: Cove.text("Archives")
        case .app: Cove.text("Apps")
        }
    }
}

extension SearchRules.Age {
    var title: String {
        switch self {
        case .today: text("Changed Today")
        case .week: text("Last 7 Days")
        case .month: text("Last 30 Days")
        case .year: text("Last 12 Months")
        case .older: text("More Than a Year Ago")
        }
    }
}

extension SearchRules.Size {
    var title: String {
        func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        return switch self {
        case .empty: text("Empty")
        case .small: text("Smaller than %@", size(1_000_000))
        case .over10MB: text("Larger than %@", size(10_000_000))
        case .over100MB: text("Larger than %@", size(100_000_000))
        case .over1GB: text("Larger than %@", size(1_000_000_000))
        case .over10GB: text("Larger than %@", size(10_000_000_000))
        }
    }
}

extension SearchRules {
    var title: String { [kind?.title, size?.title, age?.title].compactMap { $0 }.joined(separator: ", ") }
}

extension SavedSearch {
    /// What it is called until someone thinks of something better.
    var usualName: String {
        let words = words.trimmingCharacters(in: .whitespaces)
        return [words.isEmpty ? nil : "“\(words)”", rules.isEmpty ? nil : rules.title].compactMap { $0 }.joined(separator: ", ")
    }

    /// Nil if cancelled or left empty.
    static func askForName(_ name: String, title: String, button: String, window: NSWindow?) async -> String? {
        let alert = NSAlert(), field = NSTextField(string: name)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        field.placeholderString = Cove.text("Name")
        alert.messageText = title
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: Cove.text("Cancel"))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        let answer = if let window { await alert.beginSheetModal(for: window) } else { alert.runModal() }
        let given = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return answer == .alertFirstButtonReturn && !given.isEmpty ? given : nil
    }
}
