import AppKit
import CoveCore
import QuickLookUI
import SwiftUI

enum ViewMode: String, CaseIterable { case icons, list, columns

    var index: Int { Self.allCases.firstIndex(of: self)! }
    var title: String {
        switch self {
        case .icons: text("as Icons")
        case .list: text("as List")
        case .columns: text("as Columns")
        }
    }
    var symbol: String {
        switch self {
        case .icons: "square.grid.2x2"
        case .list: "list.bullet"
        case .columns: "rectangle.split.3x1"
        }
    }
}

/// The folder contents, as a sortable list with folders that unfold or as icons, plus the path bar.
final class FolderViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuItemValidation,
    NSMenuDelegate, NSTextFieldDelegate, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    /// A folder or file on screen. Kept across reloads so selection and unfolded folders survive.
    final class Node: NSObject {
        let url: URL
        var item: FileItem?
        /// Nil until the folder has been read.
        var children: [Node]?
        var isReading = false
        var needsAnotherRead = false
        lazy var canonicalPath = DirectoryReader.canonicalPath(url)

        init(url: URL, item: FileItem?) { self.url = url; self.item = item }
    }

    var onOpenFolder: ((URL) -> Void)?
    var onOpenInTabs: (([URL]) -> Void)?
    var onRevealFile: ((URL) -> Void)?
    /// The filter was cleared from here, for example by opening another folder.
    var onFilterCleared: (() -> Void)?
    var onSwitchFocus: (() -> Void)?
    /// The keyboard or mouse came here.
    var onFocus: (() -> Void)?
    var onRenameMany: (() -> Void)?
    var onCompare: ((_ left: URL, _ right: URL) -> Void)?
    /// What is chosen in the other pane, if it is one thing.
    var comparePartner: (() -> (item: FileItem, isLeft: Bool)?)?
    /// What comparing found out, by path.
    var marks: [String: FolderCompare.State] = [:] { didSet { if marks != oldValue { refreshLooks() } } }
    func mark(of file: FileItem) -> FolderCompare.State? { marks.isEmpty ? nil : marks[file.url.standardizedFileURL.path] }
    var onOpenBeside: ((URL) -> Void)?
    var onShelve: (([URL]) -> Void)?
    var onSendAcross: ((_ files: [URL], _ moving: Bool) -> Void)?
    /// The selection or the files changed.
    var onChange: (() -> Void)?

    var selectedItems: [FileItem] { selectedNodes(in: mode).compactMap(\.item) }
    var allItems: [FileItem] { root.children?.compactMap(\.item) ?? [] }

    /// With two panes, the one that is not in use steps back a little.
    var isDimmed = false { didSet { for part in [pathBar, status] { part.alphaValue = isDimmed ? 0.45 : 1 } } }
    var onFolderGone: (() -> Void)?
    var showsHiddenFiles = false

    let outline = KeyOutlineView()
    let icons = FileCollectionView()
    let iconLayout = IconLayout()
    let columns = ColumnsView()
    /// What the icon view shows. Differs from the root's children only while a folder is loading.
    private(set) var iconNodes: [Node] = []
    /// The top level of the list, after filtering.
    private(set) var shownRoot: [Node] = []
    var iconAnchor: Int?
    var iconLead: Int?
    var typing = TypeSelect()
    private let scroll = NSScrollView()
    private let iconScroll = NSScrollView()
    let pathBar = PathBar()
    let header = PaneHeader()
    private var topWithHeader: [NSLayoutConstraint] = [], topAlone: [NSLayoutConstraint] = [], topWithSearch: [NSLayoutConstraint] = []
    private var searchTop = NSLayoutConstraint(), searchTopWithHeader = NSLayoutConstraint()
    private let status = NSTextField(labelWithString: "")
    private var statusEnd = NSLayoutConstraint()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let allowButton = NSButton(title: text("Open System Settings"), target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private let cancelButton = NSButton(), pauseButton = NSButton()

    private(set) var root = Node(url: .homeDirectory, item: nil)
    private var order = ListOrder()
    private var watcher: FolderWatcher?
    /// Items to select, by path, as soon as they show up in the list.
    private var pathsToSelect: Set<String> = []
    private var renameWhenShown = false

    private struct Renaming { let node: Node; let cell: any NameCell; let field: NSTextField }
    private var renaming: Renaming?
    /// A folder changed while a name was being typed. It is read again afterwards.
    private var missedChanges = false
    /// Folders that were read for the first time while a name was being typed. Nothing else would read them again.
    private var missedFolders: [Node] = []

    let dropRules = DropRules()
    var draggedURLs: [URL] = []

    private let dates: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()
    private let sizes: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    // MARK: View

    override func loadView() {
        view = NSView()

        let listColumns: [(ListOrder.Key, String, CGFloat, CGFloat)] = [
            (.name, "Name", 340, 160), (.modified, "Date Modified", 142, 138), (.size, "Size", 90, 84), (.kind, "Kind", 150, 70),
        ]
        for (key, title, width, minimum) in listColumns {
            let column = NSTableColumn(identifier: .init(key.rawValue))
            column.title = text(title)
            column.width = width
            column.minWidth = minimum
            column.sortDescriptorPrototype = NSSortDescriptor(key: key.rawValue, ascending: key == .name || key == .kind)
            outline.addTableColumn(column)
        }
        let place = NSTableColumn(identifier: Self.whereColumn)
        place.title = text("Where")
        place.width = 180
        outline.addTableColumn(place)
        let found = NSTableColumn(identifier: Self.foundColumn)
        found.title = text("Found in the File")
        found.width = 300
        found.minWidth = 100
        outline.addTableColumn(found)
        outline.outlineTableColumn = outline.tableColumns.first
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.style = .inset
        outline.rowSizeStyle = .custom
        outline.rowHeight = 20
        outline.intercellSpacing = NSSize(width: 12, height: 0)
        outline.usesAlternatingRowBackgroundColors = true
        outline.allowsMultipleSelection = true
        outline.autosaveName = "FileList"
        outline.autosaveTableColumns = true
        // The saved columns may come from a window with two panes.
        for key in [ListOrder.Key.kind, .size, .modified] { outline.tableColumn(withIdentifier: .init(key.rawValue))?.isHidden = false }
        place.isHidden = true
        found.isHidden = true
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(doubleClicked(_:))
        outline.setAccessibilityLabel(text("Files"))
        if outline.sortDescriptors.isEmpty {
            outline.sortDescriptors = [NSSortDescriptor(key: ListOrder.Key.name.rawValue, ascending: true)]
        }
        adoptSortOrder()

        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu
        outline.onKey = { [weak self] in self?.handleKey($0) ?? false }
        outline.onFocus = { [weak self] in self?.onFocus?() }
        icons.onFocus = { [weak self] in self?.onFocus?() }
        let iconMenu = NSMenu()
        iconMenu.delegate = self
        icons.menu = iconMenu
        setUpIcons()
        outline.registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        outline.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        outline.setDraggingSourceOperationMask([.copy, .move, .generic, .delete], forLocal: false)

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(filesChanged), name: FileChanges.didFinish, object: nil)
        center.addObserver(self, selector: #selector(cutChanged), name: NSPasteboard.cutChanged, object: nil)
        center.addObserver(self, selector: #selector(cutChanged), name: NSApplication.didBecomeActiveNotification, object: nil)
        cutPaths = NSPasteboard.forFiles.cutPaths
        center.addObserver(self, selector: #selector(refreshLooks), name: FileChanges.attributesChanged, object: nil)
        center.addObserver(self, selector: #selector(activityChanged), name: FileChanges.activityChanged, object: nil)

        scroll.documentView = outline
        scroll.hasHorizontalScroller = true
        iconScroll.documentView = icons
        iconScroll.drawsBackground = false
        for part in [scroll, iconScroll] {
            part.hasVerticalScroller = true
            part.autohidesScrollers = true
        }
        columns.owner = self
        showOnlyCurrentView()

        pathBar.onGo = { [weak self] in self?.onOpenFolder?($0) }
        pathBar.onTerminal = { [weak self] in self?.openTerminal(at: $0) }
        pathBar.onReveal = { [weak self] in self?.onRevealFile?($0) }
        pathBar.onLeave = { [weak self] in
            guard let self else { return }
            view.window?.makeFirstResponder(activeView)
        }

        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingMiddle
        status.setContentHuggingPriority(.required, for: .horizontal)
        status.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(openActivities(_:))))
        pauseButton.isBordered = false
        pauseButton.target = self
        pauseButton.action = #selector(pauseActivity(_:))
        pauseButton.isHidden = true
        cancelButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: text("Cancel"))
        cancelButton.isBordered = false
        cancelButton.toolTip = text("Cancel")
        cancelButton.target = self
        cancelButton.action = #selector(cancelActivity(_:))
        cancelButton.isHidden = true

        message.alignment = .center
        message.textColor = .secondaryLabelColor
        message.isHidden = true
        message.isSelectable = false
        allowButton.target = self
        allowButton.action = #selector(openPrivacy(_:))
        allowButton.isHidden = true
        NotificationCenter.default.addObserver(self, selector: #selector(tryAgain), name: NSApplication.didBecomeActiveNotification, object: nil)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        let line = NSBox()
        line.boxType = .separator
        scope.target = self
        scope.action = #selector(scopeChosen(_:))
        searchBar.inside.target = self
        searchBar.inside.action = #selector(insideChosen(_:))
        searchBar.inside.state = searchesInside ? .on : .off
        searchBar.onChange = { [weak self] in self.map { $0.rules = $0.searchBar.rules } }
        searchBar.isHidden = true
        header.isHidden = true
        header.onChoose = { [weak self] in
            guard let self else { return }
            view.window?.makeFirstResponder(activeView)
        }
        topAlone = [scroll, iconScroll, columns].map { $0.topAnchor.constraint(equalTo: view.topAnchor) }
        topWithHeader = [scroll, iconScroll, columns].map { $0.topAnchor.constraint(equalTo: header.bottomAnchor) }
        topWithSearch = [scroll, iconScroll, columns].map { $0.topAnchor.constraint(equalTo: searchBar.bottomAnchor) }
        for part in [scroll, iconScroll, columns, header, searchBar, line, pathBar, status, pauseButton, cancelButton, message, allowButton, spinner] as [NSView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        statusEnd = status.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14)
        searchTop = searchBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
        searchTopWithHeader = searchBar.topAnchor.constraint(equalTo: header.bottomAnchor)
        searchTop.isActive = true
        NSLayoutConstraint.activate(topAlone)
        NSLayoutConstraint.activate([
            searchBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            searchBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: PaneHeader.height),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: line.topAnchor),
            iconScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            iconScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            iconScroll.bottomAnchor.constraint(equalTo: line.topAnchor),
            columns.leadingAnchor.constraint(equalTo: view.leadingAnchor), columns.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            columns.bottomAnchor.constraint(equalTo: line.topAnchor),
            pauseButton.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -6),
            pauseButton.centerYAnchor.constraint(equalTo: pathBar.centerYAnchor),
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -28),
            pathBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            pathBar.centerYAnchor.constraint(equalTo: view.bottomAnchor, constant: -14),
            pathBar.heightAnchor.constraint(equalToConstant: 24),
            status.leadingAnchor.constraint(equalTo: pathBar.trailingAnchor, constant: 12),
            status.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.6),
            statusEnd,
            cancelButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            cancelButton.centerYAnchor.constraint(equalTo: pathBar.centerYAnchor),
            status.centerYAnchor.constraint(equalTo: pathBar.centerYAnchor),
            message.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
            allowButton.topAnchor.constraint(equalTo: message.bottomAnchor, constant: 12),
            allowButton.centerXAnchor.constraint(equalTo: message.centerXAnchor),
            spinner.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
    }

    /// Remembered widths can be a little too wide for this window.
    override func viewDidAppear() {
        super.viewDidAppear()
        outline.sizeToFit()
    }

    /// One of two panes: it gets its own bar, and only names, dates and sizes.
    var isNarrow = false {
        didSet {
            guard isNarrow != oldValue else { return }
            header.isHidden = !isNarrow
            showTop()
            showColumns()
            view.layoutSubtreeIfNeeded()
            outline.sizeToFit()
        }
    }

    /// The files begin below whatever stands above them.
    private func showTop() {
        NSLayoutConstraint.deactivate(topAlone + topWithHeader + topWithSearch + [searchTop, searchTopWithHeader])
        (isNarrow ? searchTopWithHeader : searchTop).isActive = true
        NSLayoutConstraint.activate(!searchBar.isHidden ? topWithSearch : isNarrow ? topWithHeader : topAlone)
    }

    /// While searching, other things about the files matter.
    private func showColumns() {
        let isAway = searchResults != nil && searchesSubfolders, hasLines = searchResults != nil && isLookingInside
        let hidden: [(NSUserInterfaceItemIdentifier, Bool)] = [
            (.init(ListOrder.Key.kind.rawValue), isNarrow || hasLines), (.init(ListOrder.Key.size.rawValue), hasLines), (.init(ListOrder.Key.modified.rawValue), hasLines && isNarrow),
            (Self.whereColumn, !isAway), (Self.foundColumn, !hasLines),
        ]
        var isNew = false
        for (id, isHidden) in hidden { if let column = outline.tableColumn(withIdentifier: id), column.isHidden != isHidden { column.isHidden = isHidden; isNew = true } }
        if isNew { outline.sizeToFit() }
    }

    // MARK: Filter

    var filter = "" {
        didSet {
            guard filter != oldValue, isViewLoaded else { return }
            // Looking further down doesn't have to wait for the list of this folder.
            guard root.children != nil else { return searchAgain() }
            let selected = selectedNodes(in: mode)
            finishRenaming(cancelled: true)
            startSearch()
            showRoot()
            select(selected, scrolling: true)
            finishShowing()
            selectionChanged()
            onSearchChanged?()
        }
    }

    // MARK: Search in subfolders

    private static let whereColumn = NSUserInterfaceItemIdentifier("where"), foundColumn = NSUserInterfaceItemIdentifier("found")
    nonisolated private static let mostResults = 2000
    /// Found items while searching below this folder, otherwise nil.
    private(set) var searchResults: [Node]?
    /// The real place of the folder that is searched.
    private var searchBase = ""
    private var searchStop: FileOperations.Cancellation?
    private(set) var isSearching = false
    let searchBar = SearchBar()
    var scope: NSSegmentedControl { searchBar.scope }
    /// Where the words are in the files that were found.
    private(set) var foundLines: [URL: FolderSearch.Found] = [:]

    /// Also what is written in the files counts. Stays as it was chosen, for all windows.
    private var usuallyInside = UserDefaults.standard.bool(forKey: Settings.searchesInside)
    /// It was switched in the settings or in another window. A kept search has its own say until then.
    func adoptSearch() {
        let now = UserDefaults.standard.bool(forKey: Settings.searchesInside)
        if now != usuallyInside { usuallyInside = now; searchesInside = insideByDefault }
    }
    /// Looking inside files on a cloud drive downloads them, so there it is off until someone asks for it.
    private var insideByDefault: Bool { usuallyInside && !CloudDrives.holds(root.url) }
    lazy var searchesInside = insideByDefault {
        didSet {
            guard searchesInside != oldValue else { return }
            searchBar.inside.state = searchesInside ? .on : .off
            searchAgain()
        }
    }
    @objc private func insideChosen(_ sender: Any?) {
        searchesInside = searchBar.inside.state == .on
        // On a cloud drive that is only meant for now.
        guard !CloudDrives.holds(root.url) else { return }
        UserDefaults.standard.set(searchesInside, forKey: Settings.searchesInside)
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }

    /// Kind, date and size.
    var rules = SearchRules() {
        didSet {
            guard rules != oldValue else { return }
            if searchBar.rules != rules { searchBar.rules = rules }
            searchAgain()
        }
    }

    /// The bar opens before the first letter is typed.
    var showsSearchBar = false { didSet { if showsSearchBar != oldValue { showSearchBar() } } }
    private func showSearchBar() {
        let isShown = showsSearchBar || isFiltering
        searchBar.canSave = isFiltering
        guard searchBar.isHidden == isShown else { return }
        searchBar.isHidden = !isShown
        showTop()
        view.layoutSubtreeIfNeeded()
    }

    private func searchAgain() {
        guard isViewLoaded, !isBeginning else { return }
        startSearch()
        showRoot()
        finishShowing()
        selectionChanged()
        onSearchChanged?()
    }
    /// Words, place or rules are others now.
    var onSearchChanged: (() -> Void)?

    /// Begins a whole search at once, also before the folder was read.
    func begin(_ search: SavedSearch) {
        isBeginning = true
        usualScope = usualScope ?? searchesSubfolders
        filter = search.words
        searchesSubfolders = search.isDeep
        searchesInside = search.isInside
        rules = search.rules
        isBeginning = false
        searchAgain()
    }
    private var isBeginning = false
    /// Where the user searches otherwise, while a kept search has its own say.
    private var usualScope: Bool?

    /// Nothing is searched for any more.
    func endSearch() {
        showsSearchBar = false
        rules = SearchRules()
        filter = ""
        searchesInside = insideByDefault
        if let usualScope { searchesSubfolders = usualScope }
        usualScope = nil
        showSearchBar()
    }

    private var isLookingInside: Bool { searchesInside && !filter.allSatisfy(\.isWhitespace) }

    var searchesSubfolders = false {
        didSet {
            guard searchesSubfolders != oldValue else { return }
            scope.selectedSegment = searchesSubfolders ? 1 : 0
            searchAgain()
        }
    }

    @objc private func scopeChosen(_ sender: Any?) {
        usualScope = nil
        searchesSubfolders = scope.selectedSegment == 1
    }

    private func startSearch() {
        guard !isBeginning else { return }
        searchStop?.cancel()
        showSearchBar()
        // Without looking further than this folder, its files are all there already.
        let isFar = isFiltering && (searchesSubfolders || isLookingInside)
        isSearching = isFar
        defer { showColumns() }
        guard isFar else { searchResults = nil; foundLines = [:]; return }
        searchResults = searchResults ?? []
        let stop = FileOperations.Cancellation()
        searchStop = stop
        let folder = root.url, hidden = showsHiddenFiles, matches = NameMatch.filter(filter, tags: Self.tagNames), shown = root
        let isDeep = searchesSubfolders, rules = rules, inside = isLookingInside ? TextSearch(filter) : nil
        // Drives below an ordinary folder are not read either.
        let isOnDrive = CloudDrives.holds(folder)
        Task {
            // Wait for a pause in typing.
            try? await Task.sleep(for: .milliseconds(200))
            guard !stop.isCancelled else { return }
            let base = await Background.run { URL(filePath: DirectoryReader.canonicalPath(folder), directoryHint: .isDirectory).standardizedFileURL.path }
            guard !stop.isCancelled else { return }
            searchBase = base
            var items: [FileItem] = [], lines: [URL: FolderSearch.Found] = [:]
            let (batches, more) = AsyncStream.makeStream(of: [FolderSearch.Found].self)
            Task {
                await Background.run { FolderSearch.find(in: folder, isDeep: isDeep, includeHidden: hidden, limit: Self.mostResults, rules: rules, inside: inside, mayRead: { isOnDrive || !CloudDrives.holds($0) }, cancellation: stop, matches: matches) { more.yield($0) } }
                more.finish()
            }
            @MainActor func show() {
                let selected = selectedNodes(in: mode), known = Dictionary((searchResults ?? []).map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
                foundLines = lines
                searchResults = order.sorted(items, measured: order.key == .size ? FolderSizes.shared.measured : [:]).map { item in
                    // An unfolded folder stays that way, also if its date is another one now.
                    guard let old = known[item.url], old.item?.isFolder == item.isFolder else { return Node(url: item.url, item: item) }
                    old.item = item
                    return old
                }
                showRoot()
                select(selected)
                finishShowing()
                selectWaiting()
                selectionChanged()
            }
            for await batch in batches {
                guard !stop.isCancelled, root === shown else { return }
                items += batch.map(\.item)
                for found in batch where found.count > 0 { lines[found.item.url] = found }
                if renaming == nil { show() }
            }
            guard !stop.isCancelled, root === shown else { return }
            isSearching = false
            if renaming == nil { show() } else { missedChanges = true }
            if order.key == .size { measureAll() }
        }
    }

    /// Puts what was found into the order chosen now, without searching again.
    private func sortResults() {
        guard let old = searchResults else { return }
        if renaming != nil { missedChanges = true; return }
        let known = Dictionary(old.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        let new = order.sorted(old.compactMap(\.item), measured: order.key == .size ? FolderSizes.shared.measured : [:]).compactMap { known[$0.url] }
        guard !zip(old, new).allSatisfy({ $0 === $1 }) else { return }
        let selected = selectedNodes(in: mode)
        searchResults = new
        showRoot()
        select(selected)
        selectionChanged()
    }

    /// The folder of a found item, seen from the folder that is searched.
    private func location(of url: URL) -> String {
        var folder = url.deletingLastPathComponent().standardizedFileURL.path
        let base = searchBase == "/" ? "/" : searchBase + "/"
        // Apple's own apps are shown together with yours.
        if base.hasPrefix("/Applications/"), folder.hasPrefix("/System/Applications/") { folder.removeFirst("/System".count) }
        return folder.hasPrefix(base) && folder != base ? String(folder.dropFirst(base.count)) : text("This Folder")
    }

    var isFiltering: Bool { !filter.allSatisfy(\.isWhitespace) || !rules.isEmpty }

    /// Puts the keyboard on the files, with something selected.
    func focusResults() {
        view.window?.makeFirstResponder(activeView)
        if selectedNodes(in: mode).isEmpty, let first = shownRoot.first { select([first], scrolling: true); selectionChanged() }
    }

    /// Names that find items by tag when typed into the filter.
    private static var tagNames: [String] { Tag.standard.map(\.name) }

    // MARK: List, icons or columns

    private func showOnlyCurrentView() {
        scroll.isHidden = mode != .list
        iconScroll.isHidden = mode != .icons
        columns.isHidden = mode != .columns
    }

    /// The user chose another order.
    var onSort: (() -> Void)?

    var mode = ViewMode.list {
        didSet {
            guard mode != oldValue, isViewLoaded else { return }
            let responder = view.window?.firstResponder as? NSView, hadFocus = responder.map { $0 === outline || $0 === icons || $0.isDescendant(of: columns) } == true
            let selected = selectedNodes(in: oldValue)
            finishRenaming(cancelled: true)
            showOnlyCurrentView()
            columns.start(root, mode == .columns ? shownRoot : [])
            if mode != .columns { pathBar.url = root.url }
            select(selected, scrolling: true)
            if hadFocus { view.window?.makeFirstResponder(activeView) }
            selectionChanged()
        }
    }

    var iconSide: CGFloat {
        get { iconLayout.metrics.side }
        set {
            guard newValue != iconSide else { return }
            let selected = selectedNodes(in: .icons)
            finishRenaming(cancelled: true)
            iconLayout.metrics = IconMetrics(side: newValue)
            showIcons()
            if mode == .icons { select(selected, scrolling: true) }
        }
    }

    /// The view that has the files, for keyboard focus.
    var activeView: NSView {
        switch mode {
        case .list: outline
        case .icons: icons
        case .columns: columns.focusView
        }
    }

    /// Where new and pasted files go. In columns that is the last folder that is open.
    var workFolder: URL { mode == .columns ? columns.folder?.url ?? root.url : root.url }

    /// Reads a folder for its column.
    func load(_ node: Node) { if node.children == nil { read(node) } }

    /// Its column was closed. The list may still have it unfolded.
    func unload(_ node: Node) { if node !== root, !outline.isItemExpanded(node) { node.children = nil } }

    func columnsChanged() {
        pathBar.url = workFolder
        selectionChanged()
    }

    private func selectedNodes(in mode: ViewMode) -> [Node] {
        switch mode {
        case .list: outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? Node }
        case .columns: columns.selected
        case .icons: icons.selectionIndexPaths.map(\.item).sorted().filter(iconNodes.indices.contains).map { iconNodes[$0] }
        }
    }

    private func select(_ nodes: [Node], scrolling: Bool = false) {
        switch mode {
        case .list:
            let rows = IndexSet(nodes.map { outline.row(forItem: $0) }.filter { $0 >= 0 })
            outline.selectRowIndexes(rows, byExtendingSelection: false)
            if scrolling, let first = rows.first { outline.scrollRowToVisible(first) }
        case .columns: columns.select(nodes, scrolling: scrolling)
        case .icons:
            let wanted = Set(nodes.map(ObjectIdentifier.init))
            let indexes = wanted.isEmpty ? [] : iconNodes.indices.filter { wanted.contains(ObjectIdentifier(iconNodes[$0])) }
            icons.selectionIndexPaths = Set(indexes.map { IndexPath(item: $0, section: 0) })
            if scrolling, let first = indexes.first {
                icons.layoutSubtreeIfNeeded()
                icons.scrollToVisible(iconLayout.grid.frame(first).insetBy(dx: 0, dy: -IconGrid.margin))
            }
        }
    }

    private func showIcons() {
        iconNodes = shownRoot
        icons.reloadData()
    }

    private func showRoot() {
        let matches = NameMatch.filter(filter, tags: isFiltering ? Self.tagNames : [])
        let all = root.children ?? []
        shownRoot = searchResults ?? (isFiltering ? all.filter { matches($0.item?.name ?? "", $0.url) && (rules.isEmpty || $0.item.map { rules.fits($0) } == true) } : all)
        outline.reloadData()
        if mode == .columns { if columns.columns.first?.node === root { columns.update(root, shownRoot) } else { columns.start(root, shownRoot) } }
        showIcons()
    }

    func selectionChanged() {
        updateStatus()
        onChange?()
        if isQuickLookOpen { QLPreviewPanel.shared()?.reloadData() }
    }

    /// Keys that work the same in both views.
    func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        guard flags.isDisjoint(with: [.command, .option, .control]) else { return false }
        switch event.keyCode {
        case 48: onSwitchFocus?()
        case 36 where !flags.contains(.shift), 76 where !flags.contains(.shift): renameSelection(nil)
        case 49 where !flags.contains(.shift): toggleQuickLook(nil)
        default: return false
        }
        return true
    }

    // MARK: Showing a folder

    func show(_ url: URL, selecting child: URL? = nil) {
        loadViewIfNeeded()
        finishRenaming(cancelled: true)
        let node = Node(url: url, item: nil), isOther = url != root.url
        if isOther, isFiltering || showsSearchBar {
            root = node
            isBeginning = true
            endSearch()
            isBeginning = false
            // The new folder is not loaded yet, so end the search here.
            startSearch()
            onFilterCleared?()
        }
        root = node
        if isOther {
            isBeginning = true
            searchesInside = insideByDefault
            isBeginning = false
        }
        searchBar.isOnDrive = CloudDrives.holds(url)
        pathsToSelect = child.map { [$0.standardizedFileURL.path] } ?? []
        renameWhenShown = false
        pathBar.url = url
        message.isHidden = true
        allowButton.isHidden = true
        startWatching()
        read(node)

        // Keep the old rows for a moment, so quick folders switch without a flash.
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard root === node, node.children == nil, message.isHidden else { return }
            showRoot()
            updateStatus()
            spinner.startAnimation(nil)
        }
    }

    func reload() {
        startWatching()
        for node in loadedFolders() { read(node) }
    }

    func stop() {
        watcher = nil
        searchStop?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    /// Selects items once they are in the list, for example after pasting them.
    func reveal(_ urls: [URL], startRenaming: Bool = false) {
        guard !urls.isEmpty else { return }
        pathsToSelect = Set(urls.map(\.standardizedFileURL.path))
        renameWhenShown = startRenaming
        for node in loadedFolders() { read(node) }
    }

    @objc private func filesChanged() {
        if searchResults != nil { startSearch() }
        for node in loadedFolders() { read(node) }
    }

    private func startWatching() {
        let watched = root
        watcher = FolderWatcher(watched.url) { [weak self] change in
            Task { @MainActor in
                guard let self, self.root === watched else { return }
                self.handle(change)
            }
        }
    }

    private func handle(_ change: FolderWatcher.Change) {
        if change.rootMoved {
            if FileManager.default.fileExists(atPath: root.url.path) { reload() } else { onFolderGone?() }
            return
        }
        // Tags may have changed in another app, which leaves the file itself as it was.
        refreshLooks()
        for node in loadedFolders() where change.everything || change.folders.contains(node.canonicalPath) {
            read(node)
        }
    }

    /// The folder on screen and every folder unfolded in it.
    private func loadedFolders() -> [Node] {
        var found = [root] + (searchResults ?? []).filter { $0.children != nil }, index = 0
        while index < found.count {
            found += (found[index].children ?? []).filter { $0.children != nil }
            index += 1
        }
        return found
    }

    private func read(_ node: Node) {
        guard !node.isReading else { node.needsAnotherRead = true; return }
        node.isReading = true
        let shown = root, url = node.url, hidden = showsHiddenFiles, order = order, measured = order.key == .size ? FolderSizes.shared.measured : [:]
        Task {
            let result = await Background.run {
                Result { order.sorted(try DirectoryReader.read(url, includeHidden: hidden), measured: measured) }
            }
            node.isReading = false
            guard root === shown else { return }
            // Files, sorting or the hidden files setting changed while reading. Show this, then read again.
            let again = node.needsAnotherRead || self.order != order || showsHiddenFiles != hidden
            node.needsAnotherRead = false
            switch result {
            case .success(let items):
                FolderSizes.shared.wasOpened(url)
                apply(items, to: node)
            case .failure(let error): fail(error, for: node)
            }
            if again { read(node) }
        }
    }

    private func apply(_ items: [FileItem], to node: Node) {
        spinner.stopAnimation(nil)
        // Rebuilding rows would throw away a half-typed name.
        if renaming != nil {
            missedChanges = true
            if node.children == nil { missedFolders.append(node) }
            return
        }
        let old = node.children
        if let old, old.count == items.count, zip(old, items).allSatisfy({ $0.item == $1 }) {
            if node === root { finishShowing() }
            selectWaiting()
            return
        }
        let known = Dictionary((old ?? []).map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        let selected = selectedNodes(in: mode)
        node.children = items.map { item in
            guard let kept = known[item.url], kept.item?.isFolder == item.isFolder else { return Node(url: item.url, item: item) }
            kept.item = item
            return kept
        }
        if node === root {
            showRoot()
        } else {
            outline.reloadItem(node, reloadChildren: true)
            columns.update(node, node.children ?? [])
        }
        select(selected)
        if node === root {
            if old == nil {
                outline.scrollRowToVisible(0)
                icons.scroll(.zero)
                iconAnchor = nil
                iconLead = nil
            }
            finishShowing()
        }
        selectWaiting()
        selectionChanged()
    }

    private func finishShowing() {
        message.stringValue = root.children?.isEmpty == true ? text("This folder is empty") : isSearching ? text("Searching …") : filter.allSatisfy(\.isWhitespace) ? text("Nothing here fits") : text("Nothing here matches “%@”", filter)
        // Nothing can be said about a folder that is still being read.
        message.isHidden = !shownRoot.isEmpty || root.children == nil && searchResults == nil
        allowButton.isHidden = true
    }

    private func selectWaiting() {
        guard !pathsToSelect.isEmpty else { return }
        let folders = mode == .icons ? [root] : loadedFolders()
        let found = (searchResults ?? folders.flatMap { $0.children ?? [] }).filter { pathsToSelect.contains($0.url.standardizedFileURL.path) }
        guard let first = found.first else { return }
        pathsToSelect = []
        select(found, scrolling: true)
        if renameWhenShown {
            renameWhenShown = false
            beginRenaming(first)
        }
        selectionChanged()
    }

    private func fail(_ error: any Error, for node: Node) {
        spinner.stopAnimation(nil)
        node.children = []
        guard node === root else {
            outline.reloadItem(node, reloadChildren: true)
            NSSound.beep()
            return
        }
        showRoot()
        updateStatus()
        let code = (error as? CocoaError)?.code
        if code == .fileReadNoSuchFile || code == .fileNoSuchFile {
            message.stringValue = text("This folder no longer exists.")
        } else if code == .fileReadNoPermission {
            // macOS privacy answers "not permitted", ordinary file permissions "denied".
            let cause = ((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError)?.code
            allowButton.isHidden = cause != Int(EPERM)
            message.stringValue = cause == Int(EPERM)
                ? text("macOS does not let Cove read this folder yet. Allow it under Privacy & Security, Files & Folders.")
                : text("You don’t have permission to read this folder.")
        } else {
            message.stringValue = error.localizedDescription
        }
        message.isHidden = false
    }

    @objc private func openPrivacy(_ sender: Any?) { Settings.openPrivacy(fullDiskAccess: false) }

    /// Back from System Settings, the folder may be allowed now.
    @objc private func tryAgain() { if !allowButton.isHidden { reload() } }

    @objc private func activityChanged() { updateStatus() }

    @objc private func cancelActivity(_ sender: Any?) {
        FileChanges.shared.activities.first { $0.isVisible }?.cancellation.cancel()
    }

    @objc private func pauseActivity(_ sender: Any?) {
        if let activity = FileChanges.shared.activities.first(where: \.isVisible) { activity.isPaused.toggle() }
    }

    /// Everything that is running or waiting, above the bar at the bottom.
    @objc private func openActivities(_ sender: Any?) {
        guard FileChanges.shared.activities.contains(where: \.isVisible) else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: ActivityList())
        popover.show(relativeTo: status.bounds, of: status, preferredEdge: .maxY)
    }

    private func updateStatus() {
        let running = FileChanges.shared.activities.filter(\.isVisible), activity = running.first
        cancelButton.isHidden = activity == nil
        pauseButton.isHidden = activity == nil
        statusEnd.constant = activity == nil ? -14 : -56
        status.toolTip = activity == nil ? nil : text("Show everything that is being copied")
        if let activity {
            let label = text(activity.isPaused ? "Continue" : "Pause")
            pauseButton.image = NSImage(systemSymbolName: activity.isPaused ? "play.circle.fill" : "pause.circle.fill", accessibilityDescription: label)
            pauseButton.toolTip = label
            status.stringValue = activity.summary + (running.count > 1 ? "  +\(running.count - 1)" : "")
            return
        }
        let shown = mode == .list ? outline.numberOfRows : mode == .icons ? iconNodes.count : columns.lastCount
        let selected = mode == .list ? outline.numberOfSelectedRows : mode == .icons ? icons.selectionIndexPaths.count : 0
        if selected > 0 {
            status.stringValue = text("%lld of %lld selected", Int64(selected), Int64(shown))
        } else {
            status.stringValue = (searchResults?.count ?? 0) >= Self.mostResults ? text("The first %@ found", Self.mostResults.formatted()) : shown == 1 ? text("1 item") : text("%lld items", Int64(shown))
        }
    }

    // MARK: Actions

    /// The items an action applies to: those the context menu was opened on, otherwise the selection.
    private func nodes(for sender: Any?) -> [Node] {
        if let nodes = (sender as? NSMenuItem)?.representedObject as? [Node] { return nodes }
        return selectedNodes(in: mode)
    }

    private func urls(for sender: Any?) -> [URL] { topLevel(nodes(for: sender).map(\.url)) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let clicked = mode == .columns ? columns.clicked(menu) : menu === outline.menu
            ? outline.item(atRow: outline.clickedRow) as? Node
            : icons.clickedIndex.flatMap { iconNodes.indices.contains($0) ? iconNodes[$0] : nil }
        guard let clicked else {
            for (title, action) in [("New Folder", #selector(BrowserWindowController.newFolder(_:))), ("Paste", #selector(BrowserWindowController.paste(_:)))] {
                menu.addItem(withTitle: text(title), action: action, keyEquivalent: "").showIcon(for: title)
                if title == "New Folder" { NewFile.addMenu(to: menu) }
            }
            menu.addItem(.separator())
            for (title, action) in [("Copy Path", #selector(copyPath(_:))), ("Open in Terminal", #selector(openTerminal(_:)))] {
                let item = menu.addItem(withTitle: text(title), action: action, keyEquivalent: "")
                item.target = self
                item.showIcon(for: title)
                // Nothing was clicked, so this is about the folder itself.
                item.representedObject = [Node]()
            }
            return
        }
        let selected = selectedNodes(in: mode)
        let nodes = selected.contains { $0 === clicked } ? selected : [clicked]
        if mode != .list, nodes.count == 1 { select(nodes); selectionChanged() }
        let openInTab = nodes.contains { $0.item?.isFolder == true } ? [("Open in New Tab", #selector(openInTab(_:)))] : []
        let openBeside = nodes.count == 1 ? openInTab.map { _ in (isNarrow ? "Open in Other Pane" : "Open Side by Side", #selector(openBeside(_:))) } : []
        let across = isNarrow ? [[("Copy to Other Pane", #selector(copyAcross(_:))), ("Move to Other Pane", #selector(moveAcross(_:)))]] : []
        let areArchives = nodes.allSatisfy { FileOperations.isArchive($0.url) && $0.item?.isFolder == false }
        let groups: [[(String, Selector)]] = [
            // Whatever a double-click does with archives, this is always here.
            [("Open", #selector(openSelection(_:)))] + (areArchives ? [("Look Inside", #selector(lookInside(_:)))] : []) + openInTab + openBeside + [("Quick Look", #selector(toggleQuickLook(_:))), ("Show in Finder", #selector(showInFinder(_:))), ("Open in Terminal", #selector(openTerminal(_:)))],
            (Settings.cutsFiles ? [("Cut", #selector(cut(_:)))] : []) + [("Copy", #selector(copy(_:))), ("Copy Path", #selector(copyPath(_:)))] + (Settings.shows(Settings.shelf) ? [("Put on Shelf", #selector(putOnShelf(_:)))] : []) + [("Duplicate", #selector(duplicateSelection(_:))), ("Rename", #selector(renameSelection(_:)))],
            (areArchives ? [("Unpack", #selector(unpackSelection(_:)))] : []) + (comparing(nodes) == nil ? [] : [("Compare", #selector(compareSelection(_:)))]) + [("Compress", #selector(compressSelection(_:))), ("Get Info", #selector(showInfo(_:)))],
        ] + across + [
            [(nodes.contains { CloudDrives.holds($0.url) } ? "Delete Permanently…" : "Move to Trash", #selector(trashSelection(_:)))],
        ]
        for (index, group) in groups.enumerated() {
            // Full folders have no empty space to right-click, so new files can be made from here as well.
            if index == groups.count - 1 { menu.addItem(.separator()); NewFile.addMenu(to: menu) }
            if index > 0 { menu.addItem(.separator()) }
            for (title, action) in group {
                let item = menu.addItem(withTitle: text(title), action: action, keyEquivalent: "")
                item.target = self
                item.showIcon(for: title)
                item.representedObject = nodes
            }
        }
        if !nodes.contains(where: { CloudDrives.holds($0.url) }) {
            let urls = nodes.map(\.url), marked = Set(Tag.standard.filter { tag in urls.allSatisfy { Tag.of($0).contains(tag) } })
            let item = NSMenuItem()
            item.view = TagRow(marked: marked) { [weak self] tag in Task { await FileChanges.shared.toggle(tag, on: urls, window: self?.view.window) } }
            menu.insertItem(item, at: menu.numberOfItems - 4)
            menu.insertItem(.separator(), at: menu.numberOfItems - 5)
        }
        if let first = menu.items.first, nodes.allSatisfy({ $0.item?.isFolder == false }) { menu.insertItem(openWithMenu(nodes), at: menu.index(of: first) + 1) }
    }

    // MARK: Open With, path and Terminal

    private func openWithMenu(_ nodes: [Node]) -> NSMenuItem {
        let item = NSMenuItem(title: text("Open With"), action: nil, keyEquivalent: ""), menu = NSMenu(), workspace = NSWorkspace.shared
        let urls = nodes.map(\.url), standard = urls.first.flatMap(workspace.urlForApplication(toOpen:))
        // Only apps that can open all of the files.
        var apps = urls.first.map(workspace.urlsForApplications(toOpen:)) ?? []
        for url in urls.dropFirst().prefix(20) { let fitting = Set(workspace.urlsForApplications(toOpen: url)); apps.removeAll { !fitting.contains($0) } }
        var seen = Set<String>()
        // Always here, also when a double-click opens another app. Not looked into on cloud drives, where that takes long.
        if !urls.contains(where: CloudDrives.holds), urls.prefix(20).allSatisfy({ OwnWindows.kind(of: $0) != nil }) {
            let isText = urls.prefix(20).allSatisfy { OwnWindows.kind(of: $0) == .text }
            let own = NSMenuItem(title: isText ? text("Edit in Cove") : text("Open in Cove"), action: #selector(editHere(_:)), keyEquivalent: "")
            own.target = self
            own.representedObject = urls
            own.showIcon(for: "Edit in Cove")
            menu.addItem(own)
            menu.addItem(.separator())
        }
        func add(_ app: URL, _ title: String) {
            let entry = NSMenuItem(title: title, action: #selector(openWithApp(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = (app, urls)
            entry.image = workspace.icon(forFile: app.path)
            entry.image?.size = NSSize(width: 16, height: 16)
            entry.keepImageVisible()
            menu.addItem(entry)
        }
        func name(_ app: URL) -> String { FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "") }
        if let standard, apps.contains(standard) {
            add(standard, text("%@ (default)", name(standard)))
            seen.insert(name(standard))
            menu.addItem(.separator())
        }
        for app in apps.sorted(by: { name($0).localizedStandardCompare(name($1)) == .orderedAscending }) where seen.insert(name(app)).inserted { add(app, name(app)) }
        if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
        let other = NSMenuItem(title: text("Other…"), action: #selector(openWithOther(_:)), keyEquivalent: "")
        other.target = self
        other.representedObject = urls
        menu.addItem(other)
        item.submenu = menu
        item.showIcon(for: "Open With")
        return item
    }

    private func open(_ urls: [URL], with app: URL) {
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: .init()) { @Sendable _, error in
            if error != nil { Task { @MainActor in NSSound.beep() } }
        }
    }

    @objc private func openWithApp(_ sender: NSMenuItem) {
        if let (app, urls) = sender.representedObject as? (URL, [URL]) { open(urls, with: app) }
    }

    @objc private func editHere(_ sender: NSMenuItem) {
        guard let urls = sender.representedObject as? [URL] else { return }
        Task { for url in urls where await !OwnWindows.show(url, beside: view.window) { NSSound.beep() } }
    }

    @objc private func openWithOther(_ sender: NSMenuItem) {
        guard let urls = sender.representedObject as? [URL], let window = view.window else { return }
        Task { if let app = await FolderChooser.choose(.apps, title: text("Choose an App"), button: text("Open"), over: window).first { open(urls, with: app) } }
    }

    // MARK: Archives, tags and info

    @objc func compressSelection(_ sender: Any?) {
        let urls = urls(for: sender), window = view.window
        Task { reveal(await FileChanges.shared.compress(urls, window: window)) }
    }

    @objc func unpackSelection(_ sender: Any?) {
        let urls = urls(for: sender).filter(FileOperations.isArchive), window = view.window
        Task { reveal(await FileChanges.shared.extract(urls, window: window)) }
    }

    @objc func lookInside(_ sender: Any?) { look(inside: urls(for: sender).filter(FileOperations.isArchive)) }

    private func look(inside archives: [URL]) {
        for url in archives { ArchiveWindows.shared.show(url, beside: view.window) { [weak self] in self?.reveal($0) } }
    }

    /// A double-click on archives does what the user chose.
    func openArchives(_ urls: [URL]) {
        let window = view.window
        switch Settings.archiveAction {
        case .unpack: Task { reveal(await FileChanges.shared.extract(urls, window: window)) }
        case .unpackAndTrash:
            Task {
                var made: [URL] = [], done: [URL] = []
                for url in urls {
                    let results = await FileChanges.shared.extract([url], window: window)
                    made += results
                    // Cloud drives have no Trash. There the archive stays.
                    if !results.isEmpty, !CloudDrives.holds(url) { done.append(url) }
                }
                if !done.isEmpty { await FileChanges.shared.delete(done, window: window) }
                reveal(made)
            }
        case .look: look(inside: urls)
        case .app:
            if let app = Settings.archiveApp { open(urls, with: app) } else { for url in urls where !NSWorkspace.shared.open(url) { NSSound.beep() } }
        }
    }

    @objc func showInfo(_ sender: Any?) {
        let items = nodes(for: sender).compactMap(\.item)
        // Nothing chosen: about the folder itself.
        InfoWindows.shared.show(items.isEmpty ? [DirectoryReader.item(at: workFolder)].compactMap(\.self) : items, beside: view.window)
    }

    /// From the menu bar, where each color is an entry of its own.
    @objc func toggleTag(_ sender: NSMenuItem) {
        guard let tag = Tag.standard.first(where: { $0.color.rawValue == sender.tag }) else { return }
        let urls = selectedNodes(in: mode).map(\.url), window = view.window
        Task { await FileChanges.shared.toggle(tag, on: urls, window: window) }
    }

    func tags(of file: FileItem) -> [Tag] { CloudDrives.holds(file.url) ? [] : Tag.of(file.url) }

    /// Paleness and tags of everything on screen.
    @objc func refreshLooks() {
        guard isViewLoaded else { return }
        for row in outline.rows(in: outline.visibleRect).lowerBound..<max(outline.rows(in: outline.visibleRect).lowerBound, NSMaxRange(outline.rows(in: outline.visibleRect))) {
            guard let file = (outline.item(atRow: row) as? Node)?.item else { continue }
            for column in 0..<outline.numberOfColumns {
                let cell = outline.view(atColumn: column, row: row, makeIfNecessary: false)
                cell?.alphaValue = paleness(file)
                if column == 0 { (cell as? FileCell)?.dots?.tags = tags(of: file); (cell as? FileCell)?.mark = mark(of: file) }
            }
        }
        for path in icons.indexPathsForVisibleItems() where iconNodes.indices.contains(path.item) {
            guard let file = iconNodes[path.item].item, let item = icons.item(at: path) as? IconItem else { continue }
            item.view.alphaValue = paleness(file)
            item.dots.tags = tags(of: file)
            item.mark = mark(of: file)
        }
        columns.eachVisible { cell, file in cell.alphaValue = paleness(file); cell.dots?.tags = tags(of: file); cell.mark = mark(of: file) }
    }

    @objc func copyPath(_ sender: Any?) {
        let nodes = nodes(for: sender)
        NSPasteboard.forFiles.write(paths: nodes.isEmpty ? [workFolder] : nodes.map(\.url))
    }

    /// Opens the chosen folder, or the folder on screen.
    @objc func openTerminal(_ sender: Any?) {
        let node = nodes(for: sender).first
        let folder = node?.item?.isFolder == true ? node!.url : node?.url.deletingLastPathComponent() ?? workFolder
        openTerminal(at: folder)
    }

    func openTerminal(at folder: URL) {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { NSSound.beep(); return }
        open([folder], with: terminal)
    }

    @objc func putOnShelf(_ sender: Any?) { onShelve?(urls(for: sender)) }

    @objc private func doubleClicked(_ sender: Any?) {
        guard let node = outline.item(atRow: outline.clickedRow) as? Node else { return }
        let selected = selectedNodes(in: .list)
        let inTabs = NSApp.currentEvent?.modifierFlags.contains(.command) == true
        open(!inTabs && selected.contains { $0 === node } ? selected : [node], inTabs: inTabs)
    }

    @objc func openSelection(_ sender: Any?) { open(nodes(for: sender), inTabs: false) }
    @objc func copyAcross(_ sender: Any?) { onSendAcross?(urls(for: sender), false) }
    @objc func moveAcross(_ sender: Any?) { onSendAcross?(urls(for: sender), true) }

    @objc func openBeside(_ sender: Any?) {
        guard let url = nodes(for: sender).first?.url else { return }
        Task { if let folder = await Background.run({ DirectoryReader.folderTarget(of: url) }) { onOpenBeside?(folder) } }
    }

    /// Two files or two folders: both chosen here, or one here and one in the other pane.
    private func comparing(_ nodes: [Node]) -> (URL, URL)? {
        guard Settings.shows(Settings.compare) else { return nil }
        var items = nodes.compactMap(\.item)
        // Left stays left, whichever pane was clicked.
        if nodes.count == 1, isNarrow, let partner = comparePartner?() { items.insert(partner.item, at: partner.isLeft ? 0 : items.count) }
        guard items.count == 2, items[0].isFolder == items[1].isFolder, items[0].url != items[1].url else { return nil }
        return (items[0].url, items[1].url)
    }
    @objc private func compareSelection(_ sender: Any?) { if let (left, right) = comparing(nodes(for: sender)) { onCompare?(left, right) } else { NSSound.beep() } }

    @objc func openInTab(_ sender: Any?) { open(nodes(for: sender), inTabs: true) }

    /// One folder opens here, several open in tabs, and files open in their apps.
    func open(_ nodes: [Node], inTabs: Bool) {
        let urls = nodes.map(\.url)
        Task {
            let resolved = await Background.run { urls.map { ($0, DirectoryReader.folderTarget(of: $0)) } }
            let folders = resolved.compactMap(\.1)
            if inTabs || resolved.count > 1 {
                if !folders.isEmpty { onOpenInTabs?(folders) }
            } else if let folder = folders.first {
                onOpenFolder?(folder)
            }
            guard !inTabs else { return }
            let archives = resolved.filter { $0.1 == nil && FileOperations.isArchive($0.0) }.map(\.0)
            if !archives.isEmpty { openArchives(archives) }
            for (url, folder) in resolved where folder == nil && !archives.contains(url) {
                if await Background.run({ OwnWindows.wants(url) }), await OwnWindows.show(url, beside: view.window) {
                    // Opened at the place where the words are.
                    if let line = foundLines[url]?.lines.first?.line { TextEditors.shared.open.first { $0.url == url }?.look(for: filter.trimmingCharacters(in: .whitespacesAndNewlines), inLine: line) }
                    continue
                }
                if !NSWorkspace.shared.open(url) { NSSound.beep() }
            }
        }
    }

    @objc func showInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting(nodes(for: sender).map(\.url))
    }

    @objc func copy(_ sender: Any?) {
        NSPasteboard.forFiles.write(files: urls(for: sender))
    }

    @objc func cut(_ sender: Any?) {
        let urls = Settings.cutsFiles ? urls(for: sender) : []
        if !urls.isEmpty { NSPasteboard.forFiles.write(cut: urls) }
    }

    /// Files that were cut are pale until they are pasted.
    private(set) var cutPaths: Set<String> = []
    @objc func cutChanged() {
        let now = NSPasteboard.forFiles.cutPaths
        guard now != cutPaths else { return }
        cutPaths = now
        refreshLooks()
    }

    func paleness(_ file: FileItem) -> CGFloat { file.isHidden || !cutPaths.isEmpty && cutPaths.contains(file.url.standardizedFileURL.path) ? 0.55 : 1 }

    @objc func duplicateSelection(_ sender: Any?) {
        let urls = urls(for: sender), window = view.window
        Task { reveal(await FileChanges.shared.duplicate(urls, window: window)) }
    }

    @objc func trashSelection(_ sender: Any?) {
        let urls = urls(for: sender), window = view.window
        guard !urls.isEmpty else { return }
        Task { await FileChanges.shared.delete(urls, window: window) }
    }

    // MARK: Renaming

    @objc func renameSelection(_ sender: Any?) {
        let nodes = nodes(for: sender)
        if nodes.count > 1 { onRenameMany?(); return }
        guard let node = nodes.first else { NSSound.beep(); return }
        beginRenaming(node)
    }

    /// The part of the file name that the list hides, such as ".app". Nil if the shown name is a translation.
    private func hiddenEnding(of item: FileItem) -> String? {
        let real = item.url.lastPathComponent.replacing(":", with: "/")
        if real == item.name { return "" }
        let ending = "." + item.url.pathExtension
        return real == item.name + ending ? ending : nil
    }

    /// The cell that shows an item's name, scrolled into view.
    func nameCell(of node: Node) -> (any NameCell)? {
        switch mode {
        case .list:
            let row = outline.row(forItem: node)
            guard row >= 0 else { return nil }
            outline.scrollRowToVisible(row)
            let column = outline.column(withIdentifier: .init(ListOrder.Key.name.rawValue))
            return outline.view(atColumn: column, row: row, makeIfNecessary: true) as? FileCell
        case .columns: return columns.cell(of: node)
        case .icons:
            guard let index = iconNodes.firstIndex(where: { $0 === node }) else { return nil }
            icons.layoutSubtreeIfNeeded()
            icons.scrollToVisible(iconLayout.grid.frame(index))
            icons.layoutSubtreeIfNeeded()
            return icons.item(at: index) as? IconItem
        }
    }

    private func beginRenaming(_ node: Node) {
        guard renaming == nil, let item = node.item, hiddenEnding(of: item) != nil,
              let cell = nameCell(of: node), let field = cell.nameField
        else { NSSound.beep(); return }
        renaming = Renaming(node: node, cell: cell, field: field)
        cell.isEditing = true
        field.delegate = self
        view.window?.makeFirstResponder(field)
        // Select the name without its ending, so typing keeps ".pdf".
        let name = item.name as NSString
        let ending = item.isFolder ? "" : name.pathExtension
        let length = ending.isEmpty ? name.length : name.length - (ending as NSString).length - 1
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: length)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(cancelOperation(_:)), renaming != nil else { return false }
        finishRenaming(cancelled: true)
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) { finishRenaming(cancelled: false) }

    private func finishRenaming(cancelled: Bool) {
        guard let current = renaming else { return }
        renaming = nil
        let typed = current.field.stringValue
        current.field.delegate = nil
        if current.field.currentEditor() != nil { view.window?.makeFirstResponder(activeView) }
        if let item = current.node.item {
            current.field.stringValue = item.name
            current.cell.isEditing = false
            if !cancelled, typed != item.name { rename(current.node.url, item, to: typed) }
        }
        if missedChanges {
            missedChanges = false
            filesChanged()
            let folders = missedFolders
            missedFolders = []
            for node in folders where node.children == nil { read(node) }
        }
    }

    private func rename(_ url: URL, _ item: FileItem, to typed: String) {
        let window = view.window, showsHidden = showsHiddenFiles
        let name = typed + (hiddenEnding(of: item) ?? "")
        let before = url.pathExtension, after = (name as NSString).pathExtension
        Task {
            if !item.isFolder, !before.isEmpty, before.lowercased() != after.lowercased() {
                let goOn = await FileChanges.shared.confirm(
                    after.isEmpty ? text("Remove the ending “.%@”?", before) : text("Change the ending from “.%@” to “.%@”?", before, after),
                    text("The file may then open in a different app, or not at all."),
                    yes: text("Change"), no: text("Keep Name"), window: window
                )
                guard goOn else { return }
            }
            if name.hasPrefix("."), !item.isHidden, !showsHidden {
                let goOn = await FileChanges.shared.confirm(
                    text("Hide “%@”?", item.name), text("Names that start with a dot are hidden in the list."),
                    yes: text("Hide"), no: text("Keep Name"), window: window
                )
                guard goOn else { return }
            }
            reveal(await FileChanges.shared.rename(url, to: name, window: window))
        }
    }

    // MARK: Drag and drop

    func outlineView(_ view: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        (item as? Node)?.url as NSURL?
    }

    func outlineView(_ view: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt point: NSPoint, forItems items: [Any]) {
        draggedURLs = topLevel(items.compactMap { ($0 as? Node)?.url })
    }

    /// Dropping on the Trash in the Dock asks the source to do the deleting.
    func outlineView(_ view: NSOutlineView, draggingSession session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        dragEnded(operation)
    }

    func dragEnded(_ operation: NSDragOperation) {
        let urls = draggedURLs
        draggedURLs = []
        guard operation == .delete, !urls.isEmpty else { return }
        Task { await FileChanges.shared.delete(urls, window: view.window) }
    }

    /// The folder a drop lands in: the folder row under the mouse, or the folder that holds the row.
    private func dropFolder(for item: Any?) -> Node {
        guard let node = item as? Node else { return root }
        if node.item?.isFolder == true { return node }
        return outline.parent(forItem: node) as? Node ?? root
    }

    func outlineView(_ view: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        let folder = dropFolder(for: item)
        view.setDropItem(folder === root ? nil : folder, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return dropRules.operation(for: info, into: folder.url)
    }

    func outlineView(_ view: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        accept(info, into: dropFolder(for: item).url)
    }

    func accept(_ info: any NSDraggingInfo, into folder: URL) -> Bool {
        let operation = dropRules.operation(for: info, into: folder), urls = info.draggingPasteboard.files
        guard !operation.isEmpty else { return false }
        if urls.isEmpty {
            let pasteboard = info.draggingPasteboard
            Task {
                guard let (files, temporary) = await pasteboard.receivePromises() else { return }
                if !files.isEmpty { reveal(await FileChanges.shared.transfer(files, to: folder, move: false, window: view.window)) }
                await Background.run { FileOperations.discardTemporaryFolder(temporary) }
            }
            return true
        }
        Task { reveal(await FileChanges.shared.transfer(urls, to: folder, move: operation == .move, window: view.window)) }
        return true
    }

    // MARK: Quick Look

    private var isQuickLookOpen: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible && QLPreviewPanel.shared().dataSource === self
    }

    @objc func toggleQuickLook(_ sender: Any?) {
        if let clicked = (sender as? NSMenuItem)?.representedObject as? [Node] {
            select(clicked)
            selectionChanged()
        }
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else if !selectedNodes(in: mode).isEmpty {
            view.window?.makeFirstResponder(activeView)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    // The system always calls these three on the main thread, but does not declare it.
    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            QLPreviewPanel.shared().dataSource = self
            QLPreviewPanel.shared().delegate = self
        }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            QLPreviewPanel.shared().dataSource = nil
            QLPreviewPanel.shared().delegate = nil
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { selectedNodes(in: mode).count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let nodes = nodes(for: nil)
        return nodes.indices.contains(index) ? nodes[index].url as NSURL : nil
    }

    /// Arrow keys keep moving through the list while the preview is open.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        let arrows: [UInt16] = mode != .icons ? [125, 126] : [123, 124, 125, 126]
        guard event.type == .keyDown, arrows.contains(event.keyCode) else { return false }
        activeView.keyDown(with: event)
        return true
    }

    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        guard let url = item?.previewItemURL, let window = view.window,
              let node = nodes(for: nil).first(where: { $0.url == url }) else { return .zero }
        if mode == .icons {
            guard let index = iconNodes.firstIndex(where: { $0 === node }), let item = icons.item(at: index) as? IconItem,
                  icons.visibleRect.intersects(item.view.frame) else { return .zero }
            return window.convertToScreen(item.iconFrameInWindow)
        }
        let cell = mode == .columns ? columns.cell(of: node, scrolling: false) : outline.view(atColumn: 0, row: outline.row(forItem: node), makeIfNecessary: false) as? NSTableCellView
        guard let cell, let icon = cell.imageView, !icon.visibleRect.isEmpty
        else { return .zero }
        return window.convertToScreen(icon.convert(icon.bounds, to: nil))
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(putOnShelf(_:)), item.representedObject == nil { item.isHidden = !Settings.shows(Settings.shelf) }
        if item.action == #selector(trashSelection(_:)), item.representedObject == nil {
            item.title = nodes(for: item).contains { CloudDrives.holds($0.url) } ? text("Delete Permanently…") : text("Move to Trash")
        }
        return switch item.action {
        case #selector(cut(_:)): Settings.cutsFiles && !nodes(for: item).isEmpty
        case #selector(unpackSelection(_:)): nodes(for: item).contains { FileOperations.isArchive($0.url) }
        case #selector(toggleTag(_:)):
            {
                let urls = selectedNodes(in: mode).map(\.url), tag = Tag.standard.first { $0.color.rawValue == item.tag }
                item.state = !urls.isEmpty && tag.map { tag in urls.prefix(200).allSatisfy { Tag.of($0).contains(tag) } } == true ? .on : .off
                return !urls.isEmpty && !urls.contains(where: CloudDrives.holds)
            }()
        case #selector(openSelection(_:)), #selector(showInFinder(_:)), #selector(copy(_:)), #selector(compressSelection(_:)), #selector(putOnShelf(_:)),
             #selector(duplicateSelection(_:)), #selector(trashSelection(_:)), #selector(toggleQuickLook(_:)), #selector(renameSelection(_:)):
            !nodes(for: item).isEmpty
        case #selector(openInTab(_:)): nodes(for: item).contains { $0.item?.isFolder == true }
        case #selector(sortBy(_:)):
            {
                item.state = order.key.rawValue == item.representedObject as? String ? .on : .off
                return true
            }()
        default: true
        }
    }

    // MARK: Sorting

    /// From the menu, for both views. Choosing the same order again reverses it.
    @objc func sortBy(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String,
              let column = outline.tableColumn(withIdentifier: .init(key)), let fresh = column.sortDescriptorPrototype else { return }
        let ascending = order.key.rawValue == key ? !order.ascending : fresh.ascending
        outline.sortDescriptors = [NSSortDescriptor(key: key, ascending: ascending)]
    }

    func adoptFoldersOnTop() {
        if order.foldersOnTop != Settings.keepsFoldersOnTop { sortAgain() }
    }

    func outlineView(_ view: NSOutlineView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
        guard !isAdoptingOrder else { return }
        sortAgain()
        onSort?()
    }

    private var isAdoptingOrder = false
    var sorting: (key: ListOrder.Key, isAscending: Bool) { (order.key, order.ascending) }

    /// The order a folder was last shown in. Right before another folder is shown there is no need to sort the old one.
    func adoptOrder(_ key: ListOrder.Key, ascending: Bool, sortingNow: Bool) {
        guard order.key != key || order.ascending != ascending else { return }
        isAdoptingOrder = true
        outline.sortDescriptors = [NSSortDescriptor(key: key.rawValue, ascending: ascending)]
        isAdoptingOrder = false
        if sortingNow { sortAgain() } else { adoptSortOrder() }
    }

    private var isSortWaiting = false
    private func sortSoon() {
        guard !isSortWaiting else { return }
        isSortWaiting = true
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            isSortWaiting = false
            if order.key == .size, renaming == nil { sortAgain() }
        }
    }

    /// Folder sizes were switched on or off.
    func adoptFolderSizes() {
        let column = outline.column(withIdentifier: .init(ListOrder.Key.size.rawValue))
        if column >= 0, outline.numberOfRows > 0 { outline.reloadData(forRowIndexes: IndexSet(0..<outline.numberOfRows), columnIndexes: [column]) }
    }

    private func sortAgain() {
        adoptSortOrder()
        let order = order, shown = root, measured = order.key == .size ? FolderSizes.shared.measured : [:]
        if order.key == .size { measureAll() }
        sortResults()
        for node in loadedFolders() {
            guard let items = node.children?.compactMap(\.item) else { continue }
            Task {
                let sorted = await Background.run { order.sorted(items, measured: measured) }
                guard root === shown, self.order == order else { return }
                apply(sorted, to: node)
            }
        }
    }

    /// Sorting needs every size, not just those on screen.
    private func measureAll() {
        for item in searchResults?.compactMap(\.item) ?? allItems { _ = FolderSizes.shared.size(of: item) { [weak self] _ in self?.sortSoon() } }
    }

    private func adoptSortOrder() {
        guard let first = outline.sortDescriptors.first, let key = first.key.flatMap(ListOrder.Key.init) else { return }
        order = ListOrder(key, ascending: first.ascending, foldersOnTop: Settings.keepsFoldersOnTop)
        outline.highlightedTableColumn = outline.tableColumn(withIdentifier: .init(key.rawValue))
    }

    // MARK: Outline

    func outlineView(_ view: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        item == nil ? shownRoot.count : (item as? Node)?.children?.count ?? 0
    }

    func outlineView(_ view: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? Node)?.children?[index] ?? shownRoot[index]
    }

    func outlineView(_ view: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let item = (item as? Node)?.item else { return false }
        return item.isFolder && !item.isSymbolicLink
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? Node, node.children == nil else { return }
        read(node)
    }

    func outlineViewItemDidExpand(_ notification: Notification) { updateStatus() }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        (notification.userInfo?["NSObject"] as? Node)?.children = nil
        updateStatus()
    }

    func outlineViewSelectionDidChange(_ notification: Notification) { if mode == .list { selectionChanged() } }

    func outlineView(_ view: NSOutlineView, typeSelectStringFor column: NSTableColumn?, item: Any) -> String? {
        column?.identifier.rawValue == ListOrder.Key.name.rawValue ? (item as? Node)?.item?.name : nil
    }

    /// Name, icon or preview, and tags, for the list and the columns.
    func fill(_ cell: FileCell, with file: FileItem) {
        cell.show(file.name)
        cell.file = file.url
        cell.alphaValue = paleness(file)
        cell.dots?.tags = tags(of: file)
        cell.mark = mark(of: file)
        cell.imageView?.image = IconStore.shared.icon(for: file) { [weak cell] icon in
            if cell?.file == file.url, cell?.preview?.isDone != true { cell?.imageView?.image = icon }
        }
        cell.preview?.cancel()
        cell.preview = !ThumbnailStore.isPicture(file.url) ? nil
            : ThumbnailStore.shared.request(for: file, side: 18, scale: view.window?.backingScaleFactor ?? 2) { [weak cell] image in
                if cell?.file == file.url { cell?.imageView?.image = image }
            }
    }

    func outlineView(_ view: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        guard let column, let file = (item as? Node)?.item else { return nil }
        if column.identifier == Self.whereColumn {
            let cell = view.makeView(withIdentifier: column.identifier, owner: nil) as? FileCell ?? FileCell(.kind, column.identifier)
            cell.show(location(of: file.url))
            return cell
        }
        if column.identifier == Self.foundColumn {
            let cell = view.makeView(withIdentifier: column.identifier, owner: nil) as? FileCell ?? FileCell(.kind, column.identifier), found = foundLines[file.url]
            cell.show(found?.lines.first.map { text("Line %@", $0.line.formatted()) + ": " + $0.text + ((found?.count ?? 0) > 1 ? "  +\((found?.count ?? 1) - 1)" : "") } ?? "")
            cell.toolTip = found.map { $0.lines.map { "\($0.line): \($0.text)" }.joined(separator: "\n") + ($0.count > $0.lines.count ? "\n…" : "") }
            return cell
        }
        guard let key = ListOrder.Key(rawValue: column.identifier.rawValue) else { return nil }
        let cell = view.makeView(withIdentifier: column.identifier, owner: nil) as? FileCell ?? FileCell(key, column.identifier)
        switch key {
        case .name:
            fill(cell, with: file)
        case .modified: cell.show(file.modified.map(dates.string) ?? "--")
        case .size:
            cell.file = file.url
            let folderSize = FolderSizes.shared.size(of: file) { [weak self, weak cell] bytes in
                guard let self else { return }
                if cell?.file == file.url { cell?.show(sizes.string(fromByteCount: bytes)) }
                if order.key == .size { sortSoon() }
            }
            cell.show((file.size ?? folderSize).map(sizes.string) ?? "--")
        case .kind: cell.show(file.kind)
        }
        return cell
    }
}

/// An outline that lets its owner handle keys first.
final class KeyOutlineView: NSOutlineView {
    /// Returns true if the key was used.
    var onKey: ((NSEvent) -> Bool)?
    var onFocus: (() -> Void)?
    /// For the tree in the sidebar: how far each level moves in. The titles above stay where they are.
    var treeStep: CGFloat = 0

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        var frame = super.frameOfCell(atColumn: column, row: row)
        let level = treeStep > 0 ? level(forRow: row) : 0
        guard level > 0 else { return frame }
        let shift = 10 + CGFloat(level - 1) * treeStep
        frame.origin.x += shift
        frame.size.width = max(0, frame.width - shift)
        return frame
    }

    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        let level = treeStep > 0 ? level(forRow: row) : 0
        guard level > 0, let item = item(atRow: row), isExpandable(item) else { return level > 0 ? .zero : super.frameOfOutlineCell(atRow: row) }
        return NSRect(x: super.frameOfCell(atColumn: 0, row: row).minX + CGFloat(level - 1) * treeStep - 4, y: rect(ofRow: row).midY - 8, width: 16, height: 16)
    }

    override func becomeFirstResponder() -> Bool {
        defer { onFocus?() }
        return super.becomeFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }
}

/// One cell of the list. Laid out by hand, which keeps scrolling smooth in very large folders.
final class FileCell: NSTableCellView, NameCell {
    private(set) var dots: TagDots?
    /// A small arrow at the end, for folders in columns.
    var pointsOn = false {
        didSet {
            guard pointsOn != oldValue else { return }
            if arrow == nil {
                let image = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil) ?? NSImage())
                image.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
                image.contentTintColor = .tertiaryLabelColor
                addSubview(image)
                arrow = image
            }
            arrow?.isHidden = !pointsOn
            needsLayout = true
        }
    }
    private var arrow: NSImageView?
    /// How it compares with the other pane.
    var mark: FolderCompare.State? {
        didSet {
            guard mark != oldValue else { return }
            if sign == nil { let new = NSImageView(); addSubview(new); sign = new }
            sign?.image = mark?.image
            sign?.toolTip = mark?.title
            sign?.isHidden = mark == nil
            needsLayout = true
        }
    }
    private var sign: NSImageView?

    var nameField: NSTextField? { textField }
    var file: URL?
    var preview: ThumbnailStore.Request?

    /// Turns the name into a text field while it is being changed.
    var isEditing = false {
        didSet {
            textField?.isEditable = isEditing
            textField?.isSelectable = isEditing
            textField?.drawsBackground = isEditing
            textField?.backgroundColor = isEditing ? .textBackgroundColor : .clear
            textField?.lineBreakMode = isEditing ? .byClipping : .byTruncatingMiddle
        }
    }

    init(_ key: ListOrder.Key, _ id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        let label = NSTextField(labelWithString: "")
        label.font = key == .name ? .systemFont(ofSize: 13, weight: .medium) : .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        label.textColor = key == .name ? .labelColor : .secondaryLabelColor
        label.alignment = key == .size ? .right : .natural
        label.lineBreakMode = key == .name ? .byTruncatingMiddle : .byTruncatingTail
        label.allowsExpansionToolTips = true
        addSubview(label)
        textField = label
        if key == .name {
            let icon = NSImageView()
            icon.imageScaling = .scaleProportionallyUpOrDown
            addSubview(icon)
            imageView = icon
            let marks = TagDots()
            marks.isHidden = true
            addSubview(marks)
            dots = marks
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ value: String) { textField?.stringValue = value }

    override func layout() {
        super.layout()
        var left: CGFloat = 0
        if let imageView {
            imageView.frame = NSRect(x: -1, y: (bounds.height - 18) / 2, width: 18, height: 18)
            left = 21
        }
        var right = bounds.width
        if pointsOn {
            arrow?.frame = NSRect(x: right - 10, y: (bounds.height - 12) / 2, width: 10, height: 12)
            right -= 14
        }
        if mark != nil {
            sign?.frame = NSRect(x: right - 15, y: ((bounds.height - 15) / 2).rounded(), width: 15, height: 15)
            right -= 20
        }
        if let dots, !dots.tags.isEmpty {
            dots.frame = NSRect(x: right - dots.width, y: ((bounds.height - TagDots.height) / 2).rounded(), width: dots.width, height: TagDots.height)
            right -= dots.width + 5
        }
        let height: CGFloat = 16
        textField?.frame = NSRect(x: left, y: (bounds.height - height) / 2, width: max(0, right - left), height: height)
    }
}
