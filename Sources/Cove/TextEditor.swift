import AppKit
import CoveCore

/// All open text windows.
final class TextEditors {
    static let shared = TextEditors()
    private(set) var open: [TextEditorController] = []

    /// Shows a file, or brings its window back. False if it cannot be shown as text.
    func show(_ url: URL, beside other: NSWindow?) async -> Bool {
        if let known = open.first(where: { $0.url == url }) { known.window?.makeKeyAndOrderFront(nil); return true }
        let loaded = await Background.run { () -> (TextFile, TextFile.Stamp?)? in
            // Asked first: a change while reading then shows as one later.
            let stamp = TextFile.Stamp(url)
            return Self.read(url).map { ($0, stamp) }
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

    /// Binary property lists as text, all others as they are. Blocking.
    nonisolated static func read(_ url: URL) -> TextFile? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard isBinaryList(data), data.count <= TextFile.largest else { return try? TextFile(data) }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)).flatMap { try? PropertyListSerialization.data(fromPropertyList: $0, format: .xml, options: 0) }.flatMap { try? TextFile($0) }
    }
    nonisolated static func isBinaryList(_ data: Data) -> Bool { data.starts(with: Data("bplist0".utf8)) }

    /// A cell still being edited is a change too.
    func finishTyping() { for editor in open { editor.side?.endEditing() } }

    /// Asks about unsaved changes, one window after the other. False if the user wants to stay.
    func closeAll() async -> Bool {
        finishTyping()
        for editor in open where await !editor.mayClose() { stayed(); return false }
        return true
    }

    /// Cove goes on after all. What was given up a moment ago counts again, so it can still be saved.
    func stayed() { for editor in open { editor.takeBackDiscarding() } }
}

/// One text file in a window: edited as it is, Markdown also formatted, CSV also as a table, and settings also as a tree.
final class TextEditorController: ScaledWindowController, NSWindowDelegate, NSTextViewDelegate, NSToolbarDelegate, NSSearchFieldDelegate {
    enum Mode: Int, CaseIterable {
        case read, edit, both
        var title: String {
            switch self {
            case .read: text("Read")
            case .edit: text("Edit")
            case .both: text("Side by Side")
            }
        }
        func symbol(_ side: (any TextSide)?) -> String {
            switch self {
            case .read: side is TableSide ? "tablecells" : side is TreeSide ? "list.bullet.indent" : "book"
            case .edit: "pencil"
            case .both: "rectangle.split.2x1"
            }
        }
    }

    private static let modeItem = NSToolbarItem.Identifier("mode"), searchItem = NSToolbarItem.Identifier("search")
    private(set) var url: URL
    private var file: TextFile
    private var stamp: TextFile.Stamp?
    /// Finds the file again after it was renamed or moved.
    private var bookmark: Data?
    let isMarkdown: Bool
    /// The table of a CSV file, or the tree of a settings file. It stands where Markdown is read.
    let sheet: TableSide?, tree: TreeSide?
    var side: (any TextSide)? { sheet ?? tree }
    private var isSideChanging = false, isFirstLook = true
    /// Binary files are only shown.
    let isFixed: Bool
    private var readSide: NSView { side?.panel ?? readerScroll }
    private weak var searchField: NSSearchToolbarItem?
    let editor: NSTextView, reader: NSTextView
    private let split = NSSplitView()
    private let editorScroll: NSScrollView, readerScroll: NSScrollView
    private weak var modeSwitch: NSSegmentedControl?
    private var rendering: Task<Void, Never>?, coloring: Task<Void, Never>?
    private var isColored = false
    /// Beside code and settings files.
    private(set) var numbers: LineNumbers?
    private var lines = LineIndex(""), line = 1
    var onClose: (() -> Void)?

    var mode: Mode { didSet { if mode != oldValue { showMode() } } }

    private var size: CGFloat { Scale.size }

    init(_ url: URL, _ file: TextFile, _ stamp: TextFile.Stamp?) {
        self.url = url
        self.file = file
        self.stamp = stamp
        bookmark = try? url.bookmarkData()
        isMarkdown = TextFile.isMarkdown(url)
        sheet = TableText.isTable(url) ? TableSide() : nil
        isFixed = TreeText.isTree(url) && TextFile.start(url, 8).map(TextEditors.isBinaryList) == true
        tree = TreeText.isTree(url) && Settings.shows(Settings.trees) ? TreeSide(ending: url.pathExtension, isFixed: isFixed) : nil
        mode = (isMarkdown || sheet != nil || tree != nil) && UserDefaults.standard.bool(forKey: Settings.startsReading) && !file.text.isEmpty ? .read : .edit
        (editorScroll, editor) = Self.textView()
        (readerScroll, reader) = Self.textView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: sheet != nil || tree != nil ? 940 : isMarkdown ? 820 : 720, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 380, height: 240)
        window.tabbingIdentifier = "text"
        super.init(window: window)
        window.delegate = self

        editor.string = file.text
        // macOS leaves the cursor at the end, so the first words typed would land there.
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.delegate = self
        editor.allowsUndo = true
        editor.isRichText = false
        editor.textContainerInset = NSSize(width: 12, height: 12)
        // Files keep exactly what was typed.
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        // Otherwise a pasted word brings a space along, and a deleted one takes a space with it, even from the indent.
        editor.smartInsertDeleteEnabled = false
        editor.setAccessibilityLabel(url.lastPathComponent)
        reader.isEditable = false
        reader.delegate = self
        reader.textContainerInset = NSSize(width: 28, height: 22)

        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(editorScroll)
        split.addArrangedSubview(readSide)
        editor.isEditable = !isFixed
        side?.onChange = { [weak self] in self?.change($0) == true }
        side?.onText = { [weak self] in self?.editor.string ?? "" }
        side?.history = history
        side?.onShow = { [weak self] in self?.sideShown() }
        window.contentView = split
        let toolbar = NSToolbar(identifier: isMarkdown ? "markdown" : sheet != nil ? "table" : tree != nil ? "tree" : "text")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        if isMarkdown {
            editorScroll.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(editorScrolled), name: NSView.boundsDidChangeNotification, object: editorScroll.contentView)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(lookForChanges), name: NSWindow.didBecomeKeyNotification, object: window)
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(historyMoved), name: name, object: history)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(adoptSettings), name: .settingsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(scaleChanged), name: Scale.changed, object: nil)
        editor.textColor = .labelColor
        lines = LineIndex(file.text)
        applySize()
        showNumbers()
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
        var parts = mode == .read ? [] : [text("Line %@ of %@", line.formatted(), lines.count.formatted())]
        if let side, mode != .edit || side.badLine != nil, let summary = side.summary { parts.append(summary) } else if mode == .read { parts.append(window?.subtitle ?? "") }
        if isFixed { parts.append(text("view only")) }
        window?.subtitle = parts.joined(separator: ", ")
    }

    // MARK: Lines

    private func showNumbers() {
        let isCode = tree != nil || !isMarkdown && CodeLanguage.of(url, firstLine: editor.string.prefix(200).prefix { $0 != "\n" }) != nil
        let isWanted = isCode && Settings.shows(Settings.lineNumbers)
        if isWanted, numbers == nil {
            let new = LineNumbers(editor, in: editorScroll)
            editorScroll.verticalRulerView = new
            numbers = new
        } else if !isWanted, numbers != nil {
            editorScroll.verticalRulerView = nil
            numbers = nil
        }
        editorScroll.hasVerticalRuler = isWanted
        editorScroll.rulersVisible = isWanted
        editorScroll.tile()
        numbers?.show(lines, current: line)
    }

    private func showLine() {
        let new = lines.line(at: editor.selectedRange().location)
        line = new
        numbers?.show(lines, current: new)
        showName()
    }

    /// Shows the first place with these words, and ⌘G goes on to the next.
    func look(for words: String, inLine number: Int) {
        guard number > 0, number <= lines.count else { return }
        if mode == .read { mode = .edit }
        let whole = editor.string as NSString, line = whole.lineRange(for: NSRange(location: lines.starts[number - 1], length: 0))
        let place = words.isEmpty ? NSRange(location: NSNotFound, length: 0) : whole.range(of: words, options: .caseInsensitive, range: line)
        editor.setSelectedRange(place.location == NSNotFound ? NSRange(location: line.location, length: 0) : place)
        window?.layoutIfNeeded()
        editor.scrollRangeToVisible(editor.selectedRange())
        guard place.location != NSNotFound else { return }
        editor.showFindIndicator(for: place)
        if NSPasteboard.forFiles === NSPasteboard.general {
            let find = NSPasteboard(name: .find)
            find.clearContents()
            find.setString(words, forType: .string)
        }
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        // While typing, the text has changed already, and its lines are counted right after.
        guard notification.object as? NSTextView === editor, lines.line(at: editor.selectedRange().location) != line else { return }
        showLine()
    }

    private func sideShown() {
        // What can't be read as a tree is shown as text, with the line in the title bar.
        if isFirstLook, mode == .read, side?.badLine != nil { isFirstLook = false; mode = .edit; return }
        isFirstLook = false
        showName()
    }

    // MARK: Reading and editing

    private func showMode() {
        side?.endEditing()
        editorScroll.isHidden = mode == .read
        readSide.isHidden = mode == .edit
        split.adjustSubviews()
        if mode == .both { split.setPosition(split.bounds.width / 2, ofDividerAt: 0) }
        modeSwitch?.selectedSegment = mode.rawValue
        window?.makeFirstResponder(mode == .read ? side?.focus ?? reader : editor)
        showName()
        if mode != .edit || checks { render() }
    }

    private func render(after delay: Duration = .zero) {
        rendering?.cancel()
        side?.outdate()
        rendering = Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            if let side { return await side.read(editor.string) }
            let source = editor.string, parsed = await Background.run { MarkdownText.parse(source) }
            guard !Task.isCancelled else { return }
            let top = readerScroll.contentView.bounds.origin
            reader.textStorage?.setAttributedString(MarkdownText.render(parsed, from: url, size: size + 1))
            readerScroll.contentView.scroll(to: top)
            readerScroll.reflectScrolledClipView(readerScroll.contentView)
        }
    }

    /// Settings are also checked while they are only text.
    private var checks: Bool { tree != nil }

    /// Puts a change of the table or tree into the text, where it can be undone like typing.
    private func change(_ change: TableText.Change) -> Bool {
        guard !isFixed, NSMaxRange(change.range) <= (editor.string as NSString).length, editor.shouldChangeText(in: change.range, replacementString: change.text) else { return false }
        editor.breakUndoCoalescing()
        isSideChanging = true
        editor.textStorage?.replaceCharacters(in: change.range, with: NSAttributedString(string: change.text, attributes: editor.typingAttributes))
        editor.didChangeText()
        isSideChanging = false
        editor.breakUndoCoalescing()
        rendering?.cancel()
        return true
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

    @objc private func scaleChanged() {
        applySize()
        if isMarkdown, mode != .edit { render() }
    }

    private func applySize() {
        editor.font = .monospacedSystemFont(ofSize: size, weight: .regular)
        side?.size = size
        numbers?.show(lines, current: line)
    }

    @objc private func adoptSettings() {
        showNumbers()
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

    /// The history of the text, also for changes in the table. Cells being edited have one of their own.
    private let history = UndoManager()
    func undoManager(for view: NSTextView) -> UndoManager? { history }

    /// Compares the text itself, so typing something and taking it back counts as no change.
    /// Sign by sign: to Swift, "ü" is the same as "u" with two dots put on it.
    var hasChanges: Bool { !isDiscarded && !(editor.string as NSString).isEqual(to: file.text) }
    private var isDiscarded = false
    func takeBackDiscarding() { isDiscarded = false; showChanges() }

    /// Undoing does not count as typing while only the table is there.
    @objc private func historyMoved() {
        lines = LineIndex(editor.string)
        showLine()
        showChanges()
        if side != nil, mode != .edit || checks { render() }
    }

    @objc private func showChanges() { window?.isDocumentEdited = hasChanges }

    func textDidChange(_ notification: Notification) {
        guard notification.object as? NSTextView === editor else { return }
        lines = LineIndex(editor.string)
        showLine()
        showChanges()
        color(after: .milliseconds(80))
        guard !isSideChanging else { return }
        // Undoing changes the text also while only the table is there.
        if mode == .both || mode == .read && side != nil || checks { render(after: .milliseconds(mode == .both ? 150 : mode == .edit ? 400 : 0)) } else { side?.outdate() }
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
    @objc func filterFolder(_ sender: Any?) {
        if mode != .edit, let searchField { return searchField.beginSearchInteraction() }
        let find = NSMenuItem()
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        (mode == .read ? reader : editor).performTextFinderAction(find)
    }
    @objc func saveText(_ sender: Any?) { Task { _ = await save() } }

    // MARK: Saving

    /// Writing can take a while on a slow disk. Saving again waits for it.
    private var saving: Task<Bool, Never>?

    /// False if the file was not written.
    func save() async -> Bool {
        while let saving { guard await saving.value else { return false } }
        let work = Task { defer { saving = nil }; return await write() }
        saving = work
        return await work.value
    }

    private func write() async -> Bool {
        side?.endEditing()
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
            // A cell still being edited is a change too.
            side?.endEditing()
            guard !hasChanges, let fresh = await Background.run({ TextEditors.read(url) }) else { return }
            side?.endEditing()
            guard !hasChanges else { return }
            let selection = editor.selectedRange()
            file = fresh
            stamp = new
            bookmark = try? url.bookmarkData()
            editor.breakUndoCoalescing()
            editor.string = fresh.text
            // Setting the text tells no one, so its lines are counted here.
            lines = LineIndex(fresh.text)
            color()
            // The old steps belong to the old text. In this one they would change the wrong places.
            history.removeAllActions()
            editor.setSelectedRange(NSRange(location: min(selection.location, (fresh.text as NSString).length), length: 0))
            showLine()
            if mode != .edit || checks { render() }
        }
    }

    // MARK: Closing

    /// Asks if something is not saved yet.
    func mayClose() async -> Bool {
        side?.endEditing()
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
        side?.endEditing()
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

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, ScaleControl.item] + (isMarkdown || side != nil ? [Self.modeItem] : []) + (side == nil ? [] : [Self.searchItem]) }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == Self.searchItem {
            let item = NSSearchToolbarItem(itemIdentifier: id)
            item.searchField.delegate = self
            item.searchField.placeholderString = text("Search")
            item.preferredWidthForSearchField = 180
            searchField = item
            return item
        }
        if id == ScaleControl.item { return ScaleControl.toolbarItem() }
        guard id == Self.modeItem else { return nil }
        let isTable = side != nil, look = sheet != nil ? text("Table") : text("Tree")
        func title(_ mode: Mode) -> String { isTable && mode != .both ? mode == .read ? look : text("Text") : mode.title }
        let images = Mode.allCases.map { NSImage(systemSymbolName: $0.symbol(side), accessibilityDescription: title($0)) ?? NSImage() }
        let views = NSSegmentedControl(images: images, trackingMode: .selectOne, target: self, action: #selector(modeChosen(_:)))
        for mode in Mode.allCases { views.setToolTip(title(mode), forSegment: mode.rawValue) }
        views.selectedSegment = mode.rawValue
        modeSwitch = views
        let item = NSToolbarItem(itemIdentifier: id)
        item.view = views
        item.label = text("View")
        return item
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField else { return }
        side?.search = field.stringValue
        if mode == .edit { findInText(field.stringValue, from: 0) }
    }

    /// Return goes on to the next place, ⇧ Return back.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard mode == .edit, let field = control as? NSSearchField, command == #selector(NSResponder.insertNewline(_:)) else { return false }
        let here = editor.selectedRange()
        if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { findInText(field.stringValue, from: here.location, backwards: true) } else { findInText(field.stringValue, from: NSMaxRange(here)) }
        return true
    }

    /// Selects the next place and shows it. Starts again at the other end.
    func findInText(_ wanted: String, from start: Int, backwards: Bool = false) {
        guard !wanted.isEmpty else { return }
        let whole = editor.string as NSString, options: NSString.CompareOptions = backwards ? [.caseInsensitive, .diacriticInsensitive, .backwards] : [.caseInsensitive, .diacriticInsensitive]
        var found = whole.range(of: wanted, options: options, range: backwards ? NSRange(location: 0, length: start) : NSRange(location: start, length: whole.length - start))
        if found.location == NSNotFound { found = whole.range(of: wanted, options: options) }
        guard found.location != NSNotFound else { return }
        editor.setSelectedRange(found)
        editor.scrollRangeToVisible(found)
        editor.showFindIndicator(for: found)
    }

    @objc private func modeChosen(_ sender: NSSegmentedControl) { mode = Mode(rawValue: sender.selectedSegment) ?? .read }
}
