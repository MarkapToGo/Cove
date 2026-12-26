import AppKit
import CoveCore

/// All open text windows.
final class TextEditors {
    static let shared = TextEditors()
    private(set) var open: [TextEditorController] = []

    /// Whether a double-click opens this file here. Blocking.
    nonisolated static func wants(_ url: URL, text: Bool, markdown: Bool) -> Bool {
        TextFile.isMarkdown(url) ? markdown && TextFile.isText(url) : text && TextFile.opensAsText(url)
    }

    /// Shows a file, or brings its window back. False if it cannot be shown as text.
    func show(_ url: URL, beside other: NSWindow?) async -> Bool {
        if let known = open.first(where: { $0.url == url }) { known.window?.makeKeyAndOrderFront(nil); return true }
        let loaded = await Background.run { () -> (TextFile, TextFile.Stamp?)? in
            // Asked first: a change while reading then shows as one later.
            let stamp = TextFile.Stamp(url)
            return (try? Data(contentsOf: url)).flatMap { try? TextFile($0) }.map { ($0, stamp) }
        }
        guard let (file, stamp) = loaded else { return false }
        if let known = open.first(where: { $0.url == url }) { known.window?.makeKeyAndOrderFront(nil); return true }
        let editor = TextEditorController(url, file, stamp)
        editor.onClose = { [weak self, weak editor] in self?.open.removeAll { $0 === editor } }
        if let last = open.last?.window { editor.window?.setFrameTopLeftPoint(NSPoint(x: last.frame.minX + 24, y: last.frame.maxY - 24)) }
        else if let other { editor.window?.setFrameTopLeftPoint(NSPoint(x: other.frame.minX + 60, y: other.frame.maxY - 40)) } else { editor.window?.center() }
        open.append(editor)
        editor.window?.makeKeyAndOrderFront(nil)
        return true
    }

    /// Asks about unsaved changes, one window after the other. False if the user wants to stay.
    func closeAll() async -> Bool {
        for editor in open where await !editor.mayClose() { return false }
        return true
    }
}

/// One text file in a window: edited as it is, and Markdown also formatted.
final class TextEditorController: NSWindowController, NSWindowDelegate, NSTextViewDelegate, NSToolbarDelegate {
    enum Mode: Int, CaseIterable {
        case read, edit, both
        var title: String {
            switch self {
            case .read: text("Read")
            case .edit: text("Edit")
            case .both: text("Side by Side")
            }
        }
        var symbol: String {
            switch self {
            case .read: "book"
            case .edit: "pencil"
            case .both: "rectangle.split.2x1"
            }
        }
    }

    private static let sizeKey = "EditorTextSize", modeItem = NSToolbarItem.Identifier("mode")
    private(set) var url: URL
    private var file: TextFile
    private var stamp: TextFile.Stamp?
    /// Finds the file again after it was renamed or moved.
    private var bookmark: Data?
    let isMarkdown: Bool
    let editor: NSTextView, reader: NSTextView
    private let split = NSSplitView()
    private let editorScroll: NSScrollView, readerScroll: NSScrollView
    private weak var modeSwitch: NSSegmentedControl?
    private var rendering: Task<Void, Never>?, coloring: Task<Void, Never>?
    private var isColored = false
    var onClose: (() -> Void)?

    var mode: Mode { didSet { if mode != oldValue { showMode() } } }

    private var size: CGFloat {
        get { let saved = CGFloat(UserDefaults.standard.double(forKey: Self.sizeKey)); return saved >= 9 ? saved : 13 }
        set { UserDefaults.standard.set(Double(min(32, max(9, newValue))), forKey: Self.sizeKey) }
    }

    init(_ url: URL, _ file: TextFile, _ stamp: TextFile.Stamp?) {
        self.url = url
        self.file = file
        self.stamp = stamp
        bookmark = try? url.bookmarkData()
        isMarkdown = TextFile.isMarkdown(url)
        mode = !isMarkdown || file.text.isEmpty ? .edit : .read
        (editorScroll, editor) = Self.textView()
        (readerScroll, reader) = Self.textView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: isMarkdown ? 820 : 720, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 380, height: 240)
        window.tabbingIdentifier = "text"
        super.init(window: window)
        window.delegate = self

        editor.string = file.text
        editor.delegate = self
        editor.allowsUndo = true
        editor.isRichText = false
        editor.textContainerInset = NSSize(width: 12, height: 12)
        // Files keep exactly what was typed.
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.setAccessibilityLabel(url.lastPathComponent)
        reader.isEditable = false
        reader.delegate = self
        reader.textContainerInset = NSSize(width: 28, height: 22)

        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(editorScroll)
        split.addArrangedSubview(readerScroll)
        window.contentView = split
        if isMarkdown {
            let toolbar = NSToolbar(identifier: "markdown")
            toolbar.delegate = self
            toolbar.displayMode = .iconOnly
            window.toolbar = toolbar
            window.toolbarStyle = .unified
            editorScroll.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(editorScrolled), name: NSView.boundsDidChangeNotification, object: editorScroll.contentView)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(lookForChanges), name: NSWindow.didBecomeKeyNotification, object: window)
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(showChanges), name: name, object: editor.undoManager)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(adoptSettings), name: .settingsChanged, object: nil)
        editor.textColor = .labelColor
        applySize()
        showName()
        showMode()
        color()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private static func textView() -> (NSScrollView, NSTextView) {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { fatalError("a text view is inside") }
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        scroll.autohidesScrollers = true
        return (scroll, view)
    }

    private func showName() {
        window?.title = FileManager.default.displayName(atPath: url.path)
        window?.subtitle = FileManager.default.displayName(atPath: url.deletingLastPathComponent().path)
        window?.representedURL = url
    }

    // MARK: Reading and editing

    private func showMode() {
        editorScroll.isHidden = mode == .read
        readerScroll.isHidden = mode == .edit
        split.adjustSubviews()
        if mode == .both { split.setPosition(split.bounds.width / 2, ofDividerAt: 0) }
        modeSwitch?.selectedSegment = mode.rawValue
        window?.makeFirstResponder(mode == .read ? reader : editor)
        if mode != .edit { render() }
    }

    private func render(after delay: Duration = .zero) {
        rendering?.cancel()
        rendering = Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let source = editor.string, parsed = await Background.run { MarkdownText.parse(source) }
            guard !Task.isCancelled else { return }
            let top = readerScroll.contentView.bounds.origin
            reader.textStorage?.setAttributedString(MarkdownText.render(parsed, from: url, size: size + 1))
            readerScroll.contentView.scroll(to: top)
            readerScroll.reflectScrolledClipView(readerScroll.contentView)
        }
    }

    /// The formatted side follows the edited one.
    @objc private func editorScrolled() {
        guard mode == .both else { return }
        let from = editorScroll.contentView.bounds, height = editor.frame.height - from.height
        guard height > 0 else { return }
        let to = max(0, reader.frame.height - readerScroll.contentView.bounds.height) * min(1, max(0, from.minY / height))
        readerScroll.contentView.scroll(to: NSPoint(x: 0, y: to))
        readerScroll.reflectScrolledClipView(readerScroll.contentView)
    }

    private func applySize() { editor.font = .monospacedSystemFont(ofSize: size, weight: .regular) }

    @objc private func adoptSettings() {
        color()
        if mode != .edit { render() }
    }

    /// Colors the code. The colors are only for looking at: they are never saved and don't count as a change.
    private func color(after delay: Duration = .zero) {
        coloring?.cancel()
        guard CodeInk.isOn, editor.textStorage.map({ $0.length <= CodeInk.longest }) == true,
              let language = CodeLanguage.of(url, firstLine: editor.string.prefix(200).prefix { $0 != "\n" }) else {
            if isColored { editor.textColor = .labelColor; isColored = false }
            return
        }
        coloring = Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let source = editor.string, tokens = await Background.run { language.tokens(in: source) }
            // While an accent or a sign is being put together, the text view uses its own marks.
            guard !Task.isCancelled, !editor.hasMarkedText(), let storage = editor.textStorage, editor.string == source else { return }
            CodeInk.apply(tokens, to: storage)
            isColored = true
        }
    }

    /// Compares the text itself, so typing something and taking it back counts as no change.
    var hasChanges: Bool { !isDiscarded && editor.string != file.text }
    private var isDiscarded = false

    @objc private func showChanges() { window?.isDocumentEdited = hasChanges }

    func textDidChange(_ notification: Notification) {
        guard notification.object as? NSTextView === editor else { return }
        showChanges()
        color(after: .milliseconds(80))
        if mode == .both { render(after: .milliseconds(150)) }
    }

    func textView(_ view: NSTextView, clickedOnLink link: Any, at index: Int) -> Bool {
        guard let link = link as? URL else { return true }
        if !link.isFileURL {
            // Only what a browser or mail program handles. A link must not start anything else.
            if ["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(link) }
            return true
        }
        Task {
            // Files are opened as text or shown, never started.
            if await !TextEditors.shared.show(link, beside: window) {
                if FileManager.default.fileExists(atPath: link.path) { NSWorkspace.shared.activateFileViewerSelecting([link]) } else { NSSound.beep() }
            }
        }
        return true
    }

    // MARK: Menu bar

    /// The same commands as in the browser window, with the meaning they have for text.
    @objc func largerIcons(_ sender: Any?) { size += 1; applySize(); if mode != .edit { render() } }
    @objc func smallerIcons(_ sender: Any?) { size -= 1; applySize(); if mode != .edit { render() } }
    @objc func filterFolder(_ sender: Any?) {
        let find = NSMenuItem()
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        (mode == .read ? reader : editor).performTextFinderAction(find)
    }
    @objc func saveText(_ sender: Any?) { Task { _ = await save() } }

    // MARK: Saving

    /// False if the file was not written.
    func save() async -> Bool {
        guard hasChanges else { return true }
        await followFile()
        var changed = file
        changed.text = editor.string
        let data = changed.data(), files = FileChanges.shared.files, url = url
        var expected = stamp
        while true {
            let old = expected, result = await Background.run { Result { try files.save(data, to: url, unchangedSince: old) } }
            switch result {
            case .success(let new):
                stamp = new
                file = changed
                // Saving puts a new file in place of the old one.
                bookmark = try? url.bookmarkData()
                showChanges()
                NotificationCenter.default.post(name: FileChanges.didFinish, object: nil)
                return true
            case .failure(FileOperations.Problem.changedMeanwhile):
                let isGone = TextFile.Stamp(url) == nil
                let goOn = await FileChanges.shared.confirm(
                    isGone ? text("The file is no longer there.") : text("Another program has changed this file."),
                    isGone ? text("You can save the text as a new file in the same place.") : text("Saving replaces those changes with your text."),
                    yes: isGone ? text("Save as New File") : text("Save Anyway"), no: text("Cancel"), window: window
                )
                guard goOn else { return false }
                expected = TextFile.Stamp(url)
            case .failure(let error):
                await FileChanges.shared.tell(text("The file could not be saved."), error, window: window)
                return false
            }
        }
    }

    /// Renamed or moved files are still saved to the right place. One in the Trash counts as gone.
    private func followFile() async {
        guard let bookmark, TextFile.Stamp(url) == nil else { return }
        var isOld = false
        guard let found = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &isOld),
              !found.pathComponents.contains(".Trash"), !found.pathComponents.contains(".Trashes"), TextFile.Stamp(found) != nil else { return }
        url = found
        showName()
    }

    /// Shows what another program wrote, unless there are own changes. Those ask when saving.
    @objc func lookForChanges() {
        Task {
            await followFile()
            let url = url, old = stamp
            guard !hasChanges, let new = TextFile.Stamp(url), new != old else { return }
            guard let fresh = await Background.run({ (try? Data(contentsOf: url)).flatMap { try? TextFile($0) } }), !hasChanges else { return }
            let selection = editor.selectedRange()
            file = fresh
            stamp = new
            bookmark = try? url.bookmarkData()
            editor.string = fresh.text
            color()
            editor.undoManager?.removeAllActions(withTarget: editor.textStorage as Any)
            editor.setSelectedRange(NSRange(location: min(selection.location, (fresh.text as NSString).length), length: 0))
            if mode != .edit { render() }
        }
    }

    // MARK: Closing

    /// Asks if something is not saved yet.
    func mayClose() async -> Bool {
        guard hasChanges else { return true }
        window?.makeKeyAndOrderFront(nil)
        let alert = NSAlert()
        alert.messageText = text("Save the changes to “%@”?", window?.title ?? "")
        alert.informativeText = text("Without saving, your changes are lost.")
        alert.addButton(withTitle: text("Save"))
        alert.addButton(withTitle: text("Cancel")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: text("Don’t Save")).hasDestructiveAction = true
        switch await FileChanges.shared.show(alert, window) {
        case .alertFirstButtonReturn: return await save()
        case .alertThirdButtonReturn:
            isDiscarded = true
            window?.isDocumentEdited = false
            return true
        default: return false
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard hasChanges else { return true }
        Task { if await mayClose() { sender.close() } }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        rendering?.cancel()
        coloring?.cancel()
        NotificationCenter.default.removeObserver(self)
        onClose?()
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, Self.modeItem] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, Self.modeItem] }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard id == Self.modeItem else { return nil }
        let images = Mode.allCases.map { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: $0.title) ?? NSImage() }
        let views = NSSegmentedControl(images: images, trackingMode: .selectOne, target: self, action: #selector(modeChosen(_:)))
        for mode in Mode.allCases { views.setToolTip(mode.title, forSegment: mode.rawValue) }
        views.selectedSegment = mode.rawValue
        modeSwitch = views
        let item = NSToolbarItem(itemIdentifier: id)
        item.view = views
        item.label = text("View")
        return item
    }

    @objc private func modeChosen(_ sender: NSSegmentedControl) { mode = Mode(rawValue: sender.selectedSegment) ?? .read }
}
