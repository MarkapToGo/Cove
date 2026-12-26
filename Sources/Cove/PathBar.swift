import AppKit
import CoveCore

/// The folders leading to the current one. Click a name to go there, or the space beside them to edit the path.
final class PathBar: NSView, NSTextFieldDelegate {
    var onGo: ((URL) -> Void)?
    /// A path that leads to a file: go to its folder and select it.
    var onReveal: ((URL) -> Void)?
    var onLeave: (() -> Void)?

    var url = URL.homeDirectory {
        didSet {
            stopEditing()
            crumbs.url = url
            // A cloud drive starts with its own name, not with the place where it is kept.
            if CloudDrives.holds(url), let cell = crumbs.cell as? NSPathCell, let top = cell.pathComponentCells.lastIndex(where: { $0.url.map(CloudDrives.isTop) == true }) {
                cell.pathComponentCells.removeFirst(top)
            }
        }
    }

    let copyButton = NSButton()
    /// Only there if the user wants it.
    let terminalButton = NSButton()
    private var terminalWidth: NSLayoutConstraint?
    var onTerminal: ((URL) -> Void)?
    private let crumbs = CrumbControl()
    private let field = NSTextField()
    private(set) var isEditing = false

    init() {
        super.init(frame: .zero)
        crumbs.pathStyle = .standard
        crumbs.controlSize = .small
        crumbs.font = .systemFont(ofSize: 11)
        crumbs.isEditable = false
        crumbs.focusRingType = .none
        crumbs.toolTip = text("Click here to type a path")
        crumbs.onClick = { [weak self] folder in
            guard let self else { return }
            if let folder, folder.standardizedFileURL != url.standardizedFileURL { onGo?(folder) } else { edit() }
        }
        field.font = .systemFont(ofSize: 11)
        field.controlSize = .small
        field.bezelStyle = .roundedBezel
        field.isHidden = true
        field.delegate = self
        field.lineBreakMode = .byTruncatingHead
        field.cell?.isScrollable = true
        field.setAccessibilityLabel(text("Path"))
        copyButton.isBordered = false
        copyButton.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        copyButton.contentTintColor = .secondaryLabelColor
        copyButton.toolTip = text("Copy Path")
        copyButton.target = self
        copyButton.action = #selector(copyPath(_:))
        copyButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(copyButton)
        terminalButton.image = NSImage(systemSymbolName: "apple.terminal", accessibilityDescription: text("Open in Terminal"))
        terminalButton.isBordered = false
        terminalButton.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        terminalButton.contentTintColor = .secondaryLabelColor
        terminalButton.toolTip = text("Open in Terminal")
        terminalButton.target = self
        terminalButton.action = #selector(openTerminal(_:))
        terminalButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(terminalButton)
        let terminalWidth = terminalButton.widthAnchor.constraint(equalToConstant: 0)
        self.terminalWidth = terminalWidth
        NSLayoutConstraint.activate([
            terminalButton.leadingAnchor.constraint(equalTo: copyButton.trailingAnchor), terminalButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            terminalWidth, terminalButton.heightAnchor.constraint(equalToConstant: 22),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(followSettings), name: .settingsChanged, object: nil)
        followSettings()
        NSLayoutConstraint.activate([
            copyButton.leadingAnchor.constraint(equalTo: leadingAnchor), copyButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            copyButton.widthAnchor.constraint(equalToConstant: 22), copyButton.heightAnchor.constraint(equalToConstant: 22),
        ])
        showCopied(false)
        for part in [crumbs, field] as [NSView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            part.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            part.setContentHuggingPriority(.init(1), for: .horizontal)
            addSubview(part)
            NSLayoutConstraint.activate([
                part.leadingAnchor.constraint(equalTo: terminalButton.trailingAnchor, constant: 2), part.trailingAnchor.constraint(equalTo: trailingAnchor),
                part.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func followSettings() {
        let isOn = UserDefaults.standard.bool(forKey: Settings.terminalButton)
        terminalButton.isHidden = !isOn
        terminalWidth?.constant = isOn ? 24 : 0
    }

    @objc private func openTerminal(_ sender: Any?) { onTerminal?(url) }

    @objc private func copyPath(_ sender: Any?) {
        NSPasteboard.forFiles.write(paths: [url])
        showCopied(true)
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            showCopied(false)
        }
    }

    /// A check mark for a moment, so it is clear that something happened.
    private func showCopied(_ isCopied: Bool) {
        copyButton.image = NSImage(systemSymbolName: isCopied ? "checkmark" : "doc.on.doc", accessibilityDescription: text(isCopied ? "Copied" : "Copy Path"))
    }

    func edit() {
        isEditing = true
        crumbs.isHidden = true
        field.isHidden = false
        field.textColor = .labelColor
        field.stringValue = url.path(percentEncoded: false)
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    private func stopEditing() {
        guard isEditing else { return }
        isEditing = false
        crumbs.isHidden = false
        let hadFocus = field.currentEditor() != nil
        field.isHidden = true
        if hadFocus { onLeave?() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline(_:)): go()
        case #selector(NSResponder.cancelOperation(_:)): stopEditing()
        case #selector(NSResponder.insertTab(_:)): complete()
        default: return false
        }
        return true
    }

    func controlTextDidChange(_ notification: Notification) { field.textColor = .labelColor }
    func controlTextDidEndEditing(_ notification: Notification) { stopEditing() }

    private func complete() {
        let typed = field.stringValue, folder = url
        Task {
            let completed = await Background.run { TypedPath.completed(typed, in: folder) }
            guard isEditing, field.stringValue == typed else { return }
            guard let completed else { NSSound.beep(); return }
            field.stringValue = completed
            field.currentEditor()?.selectedRange = NSRange(location: (completed as NSString).length, length: 0)
        }
    }

    private func go() {
        let typed = field.stringValue, folder = url
        Task {
            let (target, isFolder) = await Background.run { () -> (URL?, Bool) in
                guard let url = TypedPath.url(typed, in: folder), FileManager.default.fileExists(atPath: url.path) else { return (nil, false) }
                let opened = DirectoryReader.folderTarget(of: url)
                return (opened ?? url, opened != nil)
            }
            guard isEditing, field.stringValue == typed else { return }
            guard let target else {
                // Keep what was typed, so a small mistake is easy to correct.
                field.textColor = .systemRed
                NSSound.beep()
                return
            }
            stopEditing()
            if isFolder { onGo?(target) } else { onReveal?(target) }
        }
    }
}

/// Tells apart clicks on a folder name and clicks beside them.
private final class CrumbControl: NSPathControl {
    var onClick: ((URL?) -> Void)?

    private var pathCell: NSPathCell? { cell as? NSPathCell }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let clicked = pathCell?.pathComponentCell(at: point, withFrame: bounds, in: self)
        onClick?(clicked?.url)
    }

    override func resetCursorRects() {
        guard let pathCell, let last = pathCell.pathComponentCells.last else { return }
        let end = pathCell.rect(of: last, withFrame: bounds, in: self)
        addCursorRect(NSRect(x: end.minX, y: 0, width: max(0, bounds.maxX - end.minX), height: bounds.height), cursor: .iBeam)
    }
}
