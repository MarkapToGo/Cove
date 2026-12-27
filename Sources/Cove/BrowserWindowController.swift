import AppKit
import CoveCore
import SwiftUI

/// Offers undo for file changes, no matter whether the sidebar or the list is active.
final class BrowserSplitViewController: NSSplitViewController {
    /// While a name is being typed, undo belongs to the typing.
    private var typing: UndoManager? { (view.window?.firstResponder as? NSTextView)?.undoManager }

    @objc func undo(_ sender: Any?) {
        if let typing { typing.undo() } else { FileChanges.shared.undo(window: view.window) }
    }

    @objc func redo(_ sender: Any?) {
        if let typing { typing.redo() } else { FileChanges.shared.redo(window: view.window) }
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        let menuItem = item as? NSMenuItem
        switch item.action {
        case #selector(undo(_:)):
            if let typing { menuItem?.title = text("Undo"); return typing.canUndo }
            let name = FileChanges.shared.undoName
            menuItem?.title = name.map { text("Undo %@", $0) } ?? text("Undo")
            return name != nil
        case #selector(redo(_:)):
            if let typing { menuItem?.title = text("Redo"); return typing.canRedo }
            let name = FileChanges.shared.redoName
            menuItem?.title = name.map { text("Redo %@", $0) } ?? text("Redo")
            return name != nil
        default:
            return super.validateUserInterfaceItem(item)
        }
    }
}

/// The files, or the photo library or the network in their place.
final class ContentController: NSViewController {
    private let files: NSViewController
    init(_ files: NSViewController) { self.files = files; super.init(nibName: nil, bundle: nil) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        view = NSView()
        fill(with: files)
    }

    private func fill(with part: NSViewController) {
        addChild(part)
        part.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(part.view)
        NSLayoutConstraint.activate([
            part.view.topAnchor.constraint(equalTo: view.topAnchor), part.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            part.view.leadingAnchor.constraint(equalTo: view.leadingAnchor), part.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    /// Nil brings the files back.
    var cover: (any Cover)? {
        didSet {
            guard cover !== oldValue else { return }
            oldValue?.stop()
            oldValue?.view.removeFromSuperview()
            oldValue?.removeFromParent()
            if let cover { fill(with: cover) }
            files.view.isHidden = cover != nil
        }
    }
}

/// Something that is shown in place of the files.
protocol Cover: NSViewController {
    var coverTitle: String { get }
    var place: SidebarViewController.Kind { get }
    func stop()
    /// Goes back one step inside. False if there is none, then the files come back.
    func goBack() -> Bool
}

/// One folder with its own history. A window shows one or two of them.
final class Pane {
    let list = FolderViewController()
    var history: NavigationHistory
    init(_ folder: URL) { history = NavigationHistory(folder) }
}

/// One browser window: sidebar on the left, folder contents on the right, tools in a drawer below.
final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation, NSSearchFieldDelegate {
    private static let viewModeKey = FolderViews.standardMode
    private static let iconSizeKey = "IconSize"
    /// These two settings apply to all windows and tabs at once.
    private static let backForward = NSToolbarItem.Identifier("BackForward")
    private static let viewSwitch = NSToolbarItem.Identifier("ViewSwitch")
    private static let searchItem = NSToolbarItem.Identifier("Filter")
    private static let splitButton = NSToolbarItem.Identifier("TwoPanes")
    private static let compareButton = NSToolbarItem.Identifier("Compare")
    private static let drawerButton = NSToolbarItem.Identifier("Drawer")
    private static let newFolderItem = NSToolbarItem.Identifier("NewFolder")

    var onClose: ((BrowserWindowController) -> Void)?
    var onOpenInTabs: (([URL]) -> Void)?
    var folder: URL { history.current }
    var viewMode: ViewMode { list.mode }

    private(set) var panes: [Pane]
    private(set) var active: Pane
    private var history: NavigationHistory { active.history }
    private var focusWatch: NSKeyValueObservation?
    private weak var compareItem: NSToolbarItem?
    var list: FolderViewController { active.list }
    private var otherPane: Pane? { panes.first { $0 !== active } }
    let sidebar = SidebarViewController()
    private let paneSplit = NSSplitViewController()
    let drawer = DrawerViewController()
    private let sidebarItem: NSSplitViewItem
    private let drawerItem: NSSplitViewItem
    private weak var backForwardItem: NSToolbarItemGroup?
    private weak var viewSwitchItem: NSToolbarItemGroup?
    private weak var filterItem: NSSearchToolbarItem?
    private weak var splitItem: NSToolbarItem?
    private var content: ContentController!
    /// Kept while the window is open, so coming back is instant.
    private var photos: PhotosViewController?
    /// The photo library, unless a test brings its own.
    lazy var photoSource: any PhotoSource = PhotoLibrary()
    var isShowingPhotos: Bool { content.cover is PhotosViewController }
    var contentPhotos: PhotosViewController? { content.cover as? PhotosViewController }
    private var isCovered: Bool { content.cover != nil }
    private(set) lazy var network = NetworkViewController()
    var contentNetwork: NetworkViewController? { content.cover as? NetworkViewController }

    private(set) lazy var trash = TrashViewController()
    private(set) lazy var drives = DrivesViewController()
    var contentTrash: TrashViewController? { content.cover as? TrashViewController }
    var contentDrives: DrivesViewController? { content.cover as? DrivesViewController }

    init(folder: URL, viewMode: ViewMode? = nil) {
        let pane = Pane(folder)
        panes = [pane]
        active = pane
        drawerItem = NSSplitViewItem(viewController: drawer)
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: true
        )
        super.init(window: window)

        let split = BrowserSplitViewController()
        sidebarItem.minimumThickness = 170
        sidebarItem.maximumThickness = 320
        split.addSplitViewItem(sidebarItem)
        let content = NSSplitViewController()
        content.splitView.isVertical = false
        paneSplit.splitView.dividerStyle = .thin
        content.addSplitViewItem(NSSplitViewItem(viewController: paneSplit))
        drawerItem.minimumThickness = 190
        drawerItem.maximumThickness = 420
        drawerItem.holdingPriority = .init(260)
        drawerItem.canCollapse = true
        drawerItem.isCollapsed = true
        content.addSplitViewItem(drawerItem)
        self.content = ContentController(content)
        let listItem = NSSplitViewItem(viewController: self.content)
        listItem.minimumThickness = 380
        split.addSplitViewItem(listItem)
        split.splitView.autosaveName = "BrowserSplit"

        let toolbar = NSToolbar(identifier: "Browser")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false

        window.contentViewController = split
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.tabbingIdentifier = "Browser"
        window.minSize = NSSize(width: 620, height: 320)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(NSSize(width: 1040, height: 640))
        window.center()
        window.setFrameAutosaveName("Browser")

        sidebar.onSelect = { [weak self] in self?.go(to: $0) }
        sidebar.onOpenInTab = { [weak self] in self?.onOpenInTabs?([$0]) }
        sidebar.onLeave = { [weak self] withTab in
            guard let self else { return }
            self.window?.makeFirstResponder((withTab ? panes[0] : active).list.activeView)
        }
        sidebar.shelf.onTransfer = { [weak self] files, moving in
            guard let self else { return }
            let pane = active, folder = pane.list.workFolder
            Task { pane.list.reveal(await FileChanges.shared.transfer(topLevel(files), to: folder, move: moving, window: self.window)) }
        }
        sidebar.onPhotos = { [weak self] in self?.showPhotos(nil) }
        sidebar.onTrash = { [weak self] in self?.showTrash(nil) }
        sidebar.onDrives = { [weak self] in self?.showDrives(nil) }
        sidebar.onAirDrop = { [weak self] in self?.airDrop($0) }
        sidebar.onNetwork = { [weak self] in self?.showNetwork(typing: false) }
        sidebar.onServer = { [weak self] in self?.connectToServer(nil) }
        sidebar.onConnectCloud = { [weak self] in self?.connectCloud(nil) }
        sidebar.onAddFolder = { [weak self] in self?.addSidebarFolder() }
        sidebar.onSearch = { [weak self] in self?.look(for: $0) }
        focusWatch = window.observe(\.firstResponder) { [weak self] _, _ in MainActor.assumeIsolated { self?.focusMoved() } }
        drawer.onClose = { [weak self] in self?.closeDrawer() }
        drawer.rename.onRename = { [weak self] in self?.renameMany($0) }
        drawer.sizes.onOpen = { [weak self] in self?.go(to: $0) }
        drawer.compare.onSplit = { [weak self] in self?.toggleTwoPanes(nil) }
        drawer.compare.onShow = { [weak self] in self?.show($0) }
        drawer.compare.onCopy = { [weak self] in self?.copyDifferences($0, toTheRight: $1) }
        drawer.compare.onResult = { [weak self] in self?.showMarks($0) }
        drawer.compare.onOpen = { [weak self] entry in
            guard let self, let result = drawer.compare.result else { return }
            Task { await CompareWindows.shared.show(result.left.appending(path: entry.path), result.right.appending(path: entry.path), beside: self.window) }
        }
        let defaults = UserDefaults.standard
        add(pane, mode: viewMode ?? defaults.string(forKey: Self.viewModeKey).flatMap(ViewMode.init) ?? .list)
        viewSwitchItem?.selectedIndex = list.mode.index
        NotificationCenter.default.addObserver(self, selector: #selector(adoptSettings), name: .settingsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(leaveMissingDrives), name: CloudDrives.changed, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(leaveMissingDrives), name: NSWorkspace.didUnmountNotification, object: nil)
        window.initialFirstResponder = list.activeView
        show(pane)
    }

    // MARK: Panes

    private func add(_ pane: Pane, mode: ViewMode) {
        let list = pane.list
        list.showsHiddenFiles = UserDefaults.standard.bool(forKey: Settings.hiddenFiles)
        list.iconSide = Self.savedIconSize
        list.mode = mode
        list.onOpenFolder = { [weak self, weak pane] in self?.go(to: $0, in: pane) }
        list.onFolderGone = { [weak self, weak pane] in if let pane { self?.leaveMissingFolder(pane) } }
        list.onRevealFile = { [weak self, weak pane] in if let pane { self?.reveal($0, in: pane) } }
        list.onFilterCleared = { [weak self, weak pane] in if pane === self?.active { self?.clearFilter() } }
        list.onOpenInTabs = { [weak self] in self?.onOpenInTabs?($0) }
        list.onSwitchFocus = { [weak self, weak pane] in if let pane { self?.focusNext(after: pane) } }
        list.onFocus = { [weak self, weak pane] in if let pane { self?.activate(pane) } }
        list.onShelve = { [weak self] in self?.shelve($0) }
        list.onOpenBeside = { [weak self, weak pane] in if let pane { self?.openBeside($0, pane) } }
        list.onSendAcross = { [weak self, weak pane] in if let pane { self?.send($0, from: pane, moving: $1) } }
        list.header.onAction = { [weak self, weak pane] in if let pane { self?.perform($0, in: pane) } }
        list.onSort = { [weak self, weak pane] in if let pane { self?.rememberView(pane) } }
        list.onCompare = { [weak self] in self?.compare($0, $1) }
        list.comparePartner = { [weak self, weak pane] in
            guard let panes = self?.panes, let other = panes.firstIndex(where: { $0 !== pane }), case let items = panes[other].list.selectedItems, items.count == 1 else { return nil }
            return (items[0], other == 0)
        }
        list.onSearchChanged = { [weak self, weak pane] in if pane === self?.active { self?.markSearch() } }
        list.searchBar.onSave = { [weak self, weak pane] in if let pane { self?.keepSearch(of: pane) } }
        list.searchBar.onClose = { [weak self, weak pane] in
            guard let self, let pane else { return }
            activate(pane)
            clearFilter()
            focusFiles()
        }
        list.onRenameMany = { [weak self] in self?.openDrawer(.rename) }
        list.onChange = { [weak self, weak pane] in if pane === self?.active { self?.updateDrawer() } }
        let item = NSSplitViewItem(viewController: list)
        item.minimumThickness = 260
        paneSplit.addSplitViewItem(item)
    }

    private func activate(_ pane: Pane) {
        guard pane !== active, panes.contains(where: { $0 === pane }) else { return }
        active = pane
        paneChanged()
    }

    /// Brings title, toolbar, sidebar and drawer in line with the pane in use.
    private func paneChanged() {
        // Comes again when the files are no longer covered.
        guard !isCovered else { return }
        for pane in panes {
            pane.list.isDimmed = panes.count > 1 && pane !== active
            pane.list.isNarrow = panes.count > 1
        }
        updateSplitButton()
        updateHeaders()
        // With two panes, each has its own buttons.
        backForwardItem?.isHidden = panes.count > 1
        viewSwitchItem?.isHidden = panes.count > 1
        compareItem?.isHidden = panes.count < 2 || !Settings.shows(Settings.compare)
        let url = history.current
        window?.title = FileManager.default.displayName(atPath: url.path)
        sidebar.markCurrent(url)
        viewSwitchItem?.selectedIndex = list.mode.index
        if let field = filterItem?.searchField, field.stringValue != list.filter { field.stringValue = list.filter }
        markSearch()
        updateBackForward()
        updateDrawer()
    }

    /// Tab goes round: first pane, second pane, sidebar.
    private func focusNext(after pane: Pane) {
        if panes.count > 1, pane === panes[0] {
            window?.makeFirstResponder(panes[1].list.activeView)
        } else if !sidebar.takeFocus(), panes.count > 1 {
            window?.makeFirstResponder(panes[0].list.activeView)
        }
    }

    @objc func toggleTwoPanes(_ sender: Any?) {
        if let other = otherPane { close(other) } else { split(showing: history.current); paneChanged() }
    }

    private func close(_ pane: Pane) {
        guard let other = panes.first(where: { $0 !== pane }) else { return }
        pane.list.stop()
        panes = [other]
        active = other
        if let item = paneSplit.splitViewItem(for: pane.list) { paneSplit.removeSplitViewItem(item) }
        paneChanged()
        focusFiles()
    }

    /// The bar above a pane was used. That pane becomes the one in use.
    private func perform(_ action: PaneHeader.Action, in pane: Pane) {
        if action == .close { close(pane); return }
        activate(pane)
        switch action {
        case .back: goBack(nil)
        case .forward: goForward(nil)
        case .up: goUp(nil)
        case .icons: showAsIcons(nil)
        case .list: showAsList(nil)
        case .columns: showAsColumns(nil)
        case .close: break
        }
        focusFiles()
    }

    private func updateHeaders() {
        for pane in panes {
            let history = pane.history
            pane.list.header.show(
                history.current, canGoBack: history.canGoBack, canGoForward: history.canGoForward,
                canGoUp: parent(of: history.current) != nil, mode: pane.list.mode, isActive: pane === active
            )
        }
    }

    private func split(showing folder: URL) {
        let pane = Pane(folder)
        panes.append(pane)
        add(pane, mode: list.mode)
        show(pane)
        // Both panes start with the same width.
        window?.layoutIfNeeded()
        paneSplit.splitView.setPosition(paneSplit.splitView.bounds.width / 2, ofDividerAt: 0)
    }

    private func updateSplitButton() {
        let isSplit = panes.count > 1, label = isSplit ? text("Back to One Pane") : text("Two Panes")
        splitItem?.image = NSImage(systemSymbolName: isSplit ? "rectangle" : "rectangle.split.2x1", accessibilityDescription: label)
        splitItem?.toolTip = label
    }

    /// Shows a folder next to the pane it was chosen in, splitting the window if needed.
    private func openBeside(_ folder: URL, _ pane: Pane) {
        if let other = panes.first(where: { $0 !== pane }) { go(to: folder, in: other) } else { split(showing: folder) }
        paneChanged()
    }

    @objc func copyToOtherPane(_ sender: Any?) { send(list.selectedItems.map(\.url), from: active, moving: false) }
    @objc func moveToOtherPane(_ sender: Any?) { send(list.selectedItems.map(\.url), from: active, moving: true) }

    private func send(_ items: [URL], from pane: Pane, moving: Bool) {
        guard let other = panes.first(where: { $0 !== pane }) else { return }
        let urls = topLevel(items), folder = other.list.workFolder
        guard !urls.isEmpty else { return }
        Task { other.list.reveal(await FileChanges.shared.transfer(urls, to: folder, move: moving, window: window)) }
    }

    // MARK: Shelf

    private func shelve(_ urls: [URL]) {
        guard Settings.shows(Settings.shelf) else { return }
        Shelf.shared.add(urls)
        // The shelf sits in the sidebar, so show that.
        sidebarItem.isCollapsed = false
    }

    @objc func openShelf(_ sender: Any?) {
        sidebarItem.isCollapsed = false
        sidebar.shelf.open()
    }

    // MARK: Photos

    @objc func showPhotos(_ sender: Any?) {
        guard !isShowingPhotos else { return }
        let shown = photos ?? PhotosViewController(photoSource)
        photos = shown
        content.cover = shown
        shown.load()
        coverChanged()
        window?.makeFirstResponder(shown.grid)
    }

    private func leaveCover() {
        guard isCovered else { return }
        content.cover = nil
        coverChanged()
        focusFiles()
    }

    /// The buttons for files make no sense beside photos or the network.
    private func coverChanged() {
        sidebar.covering = content.cover?.place
        for item in window?.toolbar?.items ?? [] where [Self.newFolderItem, Self.splitButton, Self.compareButton, Self.drawerButton, Self.searchItem, Self.viewSwitch].contains(item.itemIdentifier) {
            item.isHidden = isCovered
        }
        if let cover = content.cover {
            window?.title = cover.coverTitle
            backForwardItem?.isHidden = false
            updateBackForward()
        } else { paneChanged() }
    }

    // MARK: Trash and drives

    @objc func showTrash(_ sender: Any?) {
        guard contentTrash == nil else { return }
        content.cover = trash
        trash.model.window = window
        trash.model.start()
        coverChanged()
        window?.makeFirstResponder(trash.view)
    }

    @objc func showDrives(_ sender: Any?) {
        guard contentDrives == nil else { return }
        content.cover = drives
        drives.model.onOpen = { [weak self] in self?.sidebar.choose($0) }
        drives.model.onEject = { [weak self] in self?.sidebar.eject($0) }
        drives.model.start()
        coverChanged()
        window?.makeFirstResponder(drives.view)
    }

    @objc func toggleFolderTree(_ sender: Any?) {
        UserDefaults.standard.set(!Settings.showsTree, forKey: Settings.folderTree)
        if Settings.showsTree { sidebarItem.isCollapsed = false }
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }

    // MARK: AirDrop, servers and cloud drives

    /// Sends the given files, or the selected ones. Without any, opens the window for receiving.
    private func airDrop(_ files: [URL]) {
        let files = files.isEmpty && !isCovered ? list.selectedItems.map(\.url) : files
        if !files.isEmpty, let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: files) { service.perform(withItems: files); return }
        NSWorkspace.shared.open(URL(filePath: "/System/Library/CoreServices/Finder.app/Contents/Applications/AirDrop.app"))
    }

    private func show(sheet: NSViewController) {
        guard let controller = window?.contentViewController, window?.attachedSheet == nil else { return }
        controller.presentAsSheet(sheet)
    }

    @objc func connectToServer(_ sender: Any?) { showNetwork(typing: true) }

    /// The computers in the network, listed in place of the files.
    func showNetwork(typing: Bool) {
        network.search.onDone = { [weak self] folder in self?.go(to: folder); self?.focusFiles() }
        content.cover = network
        network.search.start()
        coverChanged()
        network.focus(onAddress: typing)
    }

    @objc func connectCloud(_ sender: Any?) {
        let form = CloudForm(), sheet = NSHostingController(rootView: CloudSheet(form: form))
        form.onDone = { [weak self, weak sheet] drive in
            if let sheet, sheet.presentingViewController != nil { sheet.dismiss(nil) }
            guard let self, let drive else { return }
            CloudDrives.shared.add(drive)
            Task { if let folder = await CloudDrives.shared.connect(drive.name, window: self.window) { self.go(to: folder); self.focusFiles() } }
        }
        show(sheet: sheet)
    }

    private func addSidebarFolder() {
        guard let window else { return }
        Task { Settings.favorites += await FolderChooser.choose(title: text("Add Folder"), button: text("Add"), allowsSeveral: true, over: window) }
    }

    // MARK: Drawer

    @objc func openHistory(_ sender: Any?) { openDrawer(.history) }

    @objc func toggleDrawer(_ sender: Any?) { if drawerItem.isCollapsed { openDrawer(drawer.tool) } else { closeDrawer() } }
    @objc func openRename(_ sender: Any?) { openDrawer(.rename) }
    @objc func openFolderSizes(_ sender: Any?) { openDrawer(.sizes) }

    // MARK: Comparing

    /// Compares the folders of both panes, or tells what is missing for that.
    @objc func compareFolders(_ sender: Any?) {
        openDrawer(.compare)
        if panes.count > 1 { drawer.compare.start() }
    }

    /// Two chosen files, or two folders. Folders get a pane each.
    private func compare(_ left: URL, _ right: URL) {
        Task {
            let folders = await Background.run { [left, right].compactMap { DirectoryReader.folderTarget(of: $0) } }
            guard folders.count == 2 else { return await CompareWindows.shared.show(left, right, beside: window) }
            if panes.count < 2 { split(showing: folders[1]) } else { go(to: folders[1], in: panes[1]) }
            go(to: folders[0], in: panes[0])
            paneChanged()
            compareFolders(nil)
        }
    }

    /// The other pane goes along, so that both show the place of the entry.
    private func show(_ entry: FolderCompare.Entry) {
        guard let result = drawer.compare.result, panes.count > 1 else { return }
        let parent = (entry.path as NSString).deletingLastPathComponent
        for (pane, base, isThere) in [(panes[0], result.left, entry.left != nil), (panes[1], result.right, entry.right != nil)] {
            let folder = parent.isEmpty ? base : base.appending(path: parent, directoryHint: .isDirectory), item = base.appending(path: entry.path)
            if pane.history.current.standardizedFileURL.path != folder.standardizedFileURL.path {
                if pane.history.visit(folder) { show(pane, selecting: isThere ? item : nil) }
            } else if isThere { pane.list.reveal([item]) }
        }
    }

    private func copyDifferences(_ entries: [FolderCompare.Entry], toTheRight: Bool) {
        guard let result = drawer.compare.result, !entries.isEmpty else { return }
        let (from, to) = toTheRight ? (result.left, result.right) : (result.right, result.left)
        // A folder brings everything in it along.
        let folders = Set(entries.filter(\.isFolder).map(\.path))
        let groups = Dictionary(grouping: entries.filter { entry in !folders.contains { entry.path.hasPrefix($0 + "/") } }) { ($0.path as NSString).deletingLastPathComponent }
        Task {
            for (parent, group) in groups.sorted(by: { $0.key < $1.key }) {
                let goal = parent.isEmpty ? to : to.appending(path: parent, directoryHint: .isDirectory)
                // Asks about files that are there already, as always.
                // Skipping some goes on with the next folder, stopping ends it all.
                guard let outcome = await FileChanges.shared.carry(group.map { from.appending(path: $0.path) }, to: goal, move: false, window: window), !outcome.wasCancelled else { break }
            }
        }
    }

    /// The signs beside the names in both panes.
    private func showMarks(_ result: FolderCompare?) {
        var marks: [String: FolderCompare.State] = [:]
        if let result {
            for (base, isLeft) in [(result.left, true), (result.right, false)] {
                let start = base.standardizedFileURL.path
                for (path, state) in result.marks(onLeft: isLeft) { marks[(start == "/" ? "" : start) + "/" + path] = state }
            }
        }
        for pane in panes { pane.list.marks = marks }
    }

    private func openDrawer(_ tool: DrawerViewController.Tool) {
        drawerItem.isCollapsed = false
        drawer.tool = tool
        updateDrawer()
        if tool == .rename { drawer.rename.focus() }
    }

    private func closeDrawer() {
        drawer.sizes.stop()
        drawer.compare.stop()
        drawerItem.isCollapsed = true
        focusFiles()
    }

    private func updateDrawer() {
        guard !drawerItem.isCollapsed else { return }
        drawer.rename.show(list.selectedItems, in: list.allItems)
        drawer.sizes.show(list.allItems, in: history.current)
        drawer.compare.includesHidden = list.showsHiddenFiles
        drawer.compare.show(panes.count > 1 ? (panes[0].history.current, panes[1].history.current) : nil)
    }

    private func renameMany(_ changes: [(url: URL, name: String)]) {
        let pane = active
        Task { pane.list.reveal(await FileChanges.shared.rename(changes, window: window)) }
    }

    // MARK: Quick jump

    @objc func quickJump(_ sender: Any?) {
        guard let window else { return }
        let nearby = list.allItems.filter(\.isFolder).map { ($0.name, $0.url) }
        QuickJump.shared.open(over: window, folder: history.current, nearby: nearby, places: sidebar.places) { [weak self] url, inTab in
            if inTab { self?.onOpenInTabs?([url]) } else { self?.go(to: url); self?.focusFiles() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Going places

    func go(to url: URL) { go(to: url, in: active) }

    private func go(to url: URL, in pane: Pane?) {
        leaveCover()
        if let pane, pane.history.visit(url) { show(pane) }
    }

    @objc func goBack(_ sender: Any?) {
        if let cover = content.cover {
            if !cover.goBack() { leaveCover() }
            return
        }
        let previous = history.current
        if active.history.goBack() { show(active, selecting: previous) }
    }

    @objc func goForward(_ sender: Any?) {
        if active.history.goForward() { show(active) }
    }

    @objc func goUp(_ sender: Any?) {
        let previous = history.current
        guard let parent = parent(of: previous) else { return }
        if active.history.visit(parent) { show(active, selecting: previous) }
    }

    @objc func goToPlace(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { go(to: url) }
    }

    // MARK: Changing files

    @objc func newFolder(_ sender: Any?) {
        let folder = list.workFolder, pane = active
        Task {
            let created = await FileChanges.shared.createFolder(in: folder, window: window)
            if folder == pane.list.workFolder { pane.list.reveal(created, startRenaming: true) }
        }
    }

    @objc func newFile(_ sender: NSMenuItem) {
        guard let kind = (sender.representedObject as? String).flatMap(NewFile.own) else { return }
        let folder = list.workFolder, pane = active
        Task {
            let created = await FileChanges.shared.makeFile(kind, in: folder, window: window)
            if folder == pane.list.workFolder { pane.list.reveal(created, startRenaming: true) }
        }
    }

    /// After Cut the files move, after Copy they are copied.
    @objc func paste(_ sender: Any?) { paste(moving: NSPasteboard.forFiles.isCut) }
    @objc func pasteMoving(_ sender: Any?) { paste(moving: true) }

    private func paste(moving: Bool) {
        let folder = list.workFolder, urls = NSPasteboard.forFiles.files, list = list
        guard !urls.isEmpty else { return }
        let wasCut = NSPasteboard.forFiles.isCut, count = NSPasteboard.forFiles.changeCount
        Task {
            let moved = await FileChanges.shared.transfer(urls, to: folder, move: moving, window: window)
            // Cut files can be pasted once. If the user cancelled, they are still waiting.
            if wasCut, !moved.isEmpty, NSPasteboard.forFiles.changeCount == count { NSPasteboard.forFiles.clearFiles() }
            list.reveal(moved)
        }
    }

    @objc func reloadFolder(_ sender: Any?) { list.reload() }

    @objc func toggleHiddenFiles(_ sender: Any?) {
        UserDefaults.standard.set(!list.showsHiddenFiles, forKey: Settings.hiddenFiles)
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }

    @objc private func adoptSettings() {
        let showsHidden = UserDefaults.standard.bool(forKey: Settings.hiddenFiles)
        if !Settings.keepsHistory { FileChanges.shared.clearHistory() }
        drawer.adoptSettings()
        compareItem?.isHidden = panes.count < 2 || isCovered || !Settings.shows(Settings.compare)
        for pane in panes {
            let list = pane.list
            if FolderViews.isOn { adoptView(pane, sortingNow: true) } else { list.iconSide = Self.savedIconSize }
            list.adoptFoldersOnTop()
            list.adoptFolderSizes()
            list.adoptSearch()
            guard showsHidden != list.showsHiddenFiles else { continue }
            list.showsHiddenFiles = showsHidden
            list.reload()
        }
        viewSwitchItem?.selectedIndex = list.mode.index
        updateHeaders()
    }

    // MARK: Path and filter

    @objc func editPath(_ sender: Any?) { list.pathBar.edit() }
    @objc func filterFolder(_ sender: Any?) { filterItem?.beginSearchInteraction() }

    func controlTextDidChange(_ notification: Notification) {
        if let field = notification.object as? NSSearchField { list.filter = field.stringValue }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.moveDown(_:)):
            list.focusResults()
        case #selector(NSResponder.cancelOperation(_:)):
            clearFilter()
            focusFiles()
        default: return false
        }
        return true
    }

    private func clearFilter() {
        filterItem?.searchField.stringValue = ""
        filterItem?.endSearchInteraction()
        list.endSearch()
    }

    /// The bar with the choices comes as soon as someone goes to the search field.
    private func focusMoved() {
        guard !isCovered, let field = filterItem?.searchField, let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor, editor.delegate === field else { return }
        list.showsSearchBar = true
    }

    // MARK: Kept searches

    private func search(in pane: Pane, name: String = "") -> SavedSearch {
        let list = pane.list
        return SavedSearch(name: name, folder: pane.history.current.path, words: list.filter.trimmingCharacters(in: .whitespaces), isDeep: list.searchesSubfolders, isInside: list.searchesInside, rules: list.rules)
    }

    /// Highlights a kept search while exactly that is on screen.
    private func markSearch() {
        var now = search(in: active)
        sidebar.search = !list.isFiltering ? nil : Settings.searches.first { (now.id, now.name) = ($0.id, $0.name); return now == $0 }?.id
    }

    private func keepSearch(of pane: Pane) {
        activate(pane)
        guard pane.list.isFiltering else { return NSSound.beep() }
        var new = search(in: pane)
        Task {
            guard let name = await SavedSearch.askForName(new.usualName, title: text("Keep This Search"), button: text("Save"), window: window) else { return }
            new.name = name
            Settings.searches.append(new)
            markSearch()
        }
    }

    /// Goes to the folder of a kept search and searches there again.
    func look(for search: SavedSearch) {
        // A cloud drive is connected first, as when going back to it.
        if let name = CloudDrives.missingDrive(for: URL(filePath: search.folder, directoryHint: .isDirectory)) {
            let before = history.current
            Task {
                let isThere = await CloudDrives.shared.connect(name, window: window) != nil
                guard history.current == before else { return }
                if isThere { lookNow(for: search) } else { sidebar.markCurrent(before) }
            }
        } else { lookNow(for: search) }
    }

    private func lookNow(for search: SavedSearch) {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: search.folder, isDirectory: &isFolder), isFolder.boolValue else {
            sidebar.markCurrent(history.current)
            let alert = NSAlert()
            alert.messageText = text("The folder of this search is not there.")
            alert.informativeText = (search.folder as NSString).abbreviatingWithTildeInPath
            if let window { alert.beginSheetModal(for: window) }
            return
        }
        let folder = URL(filePath: search.folder, directoryHint: .isDirectory)
        leaveCover()
        if history.current.standardizedFileURL.path != folder.standardizedFileURL.path { go(to: folder) } else { list.endSearch() }
        list.begin(search)
        filterItem?.searchField.stringValue = search.words
        focusFiles()
    }

    /// Goes to the folder of a file and selects it.
    private func reveal(_ file: URL, in pane: Pane) {
        let parent = file.deletingLastPathComponent()
        if parent.standardizedFileURL == pane.history.current.standardizedFileURL { pane.list.reveal([file]) }
        else if pane.history.visit(parent) { show(pane, selecting: file) }
        window?.makeFirstResponder(pane.list.activeView)
    }

    // MARK: List or icons

    private static var savedIconSize: CGFloat {
        let saved = CGFloat(UserDefaults.standard.double(forKey: iconSizeKey))
        return IconMetrics.sizes.contains(saved) ? saved : 64
    }

    @objc func showAsIcons(_ sender: Any?) { setViewMode(.icons) }
    @objc func showAsList(_ sender: Any?) { setViewMode(.list) }
    @objc func showAsColumns(_ sender: Any?) { setViewMode(.columns) }

    private func setViewMode(_ mode: ViewMode) {
        list.mode = mode
        window?.initialFirstResponder = list.activeView
        if FolderViews.isOn { rememberView(active) } else { UserDefaults.standard.set(mode.rawValue, forKey: Self.viewModeKey) }
        viewSwitchItem?.selectedIndex = mode.index
        updateHeaders()
    }

    private func rememberView(_ pane: Pane) {
        guard FolderViews.isOn else { return }
        let list = pane.list, order = list.sorting
        FolderViews.remember(.init(mode: list.mode, iconSide: list.iconSide, key: order.key, isAscending: order.isAscending), for: pane.history.current)
    }

    /// Shows a folder the way it was last seen, or like all others if it has no view of its own.
    private func adoptView(_ pane: Pane, sortingNow: Bool) {
        let look = view(for: pane.history.current)
        pane.list.adoptOrder(look.key, ascending: look.isAscending, sortingNow: sortingNow)
        pane.list.iconSide = look.iconSide
        pane.list.mode = look.mode
        if pane === active { window?.initialFirstResponder = pane.list.activeView }
    }

    private func view(for folder: URL) -> FolderViews.Look {
        FolderViews.look(of: folder) ?? .init(
            mode: UserDefaults.standard.string(forKey: Self.viewModeKey).flatMap(ViewMode.init) ?? .list, iconSide: Self.savedIconSize, key: .name, isAscending: true
        )
    }

    @objc func largerIcons(_ sender: Any?) { changeIconSize(by: 1) }
    @objc func smallerIcons(_ sender: Any?) { changeIconSize(by: -1) }

    private func iconSize(_ steps: Int) -> CGFloat? {
        let index = (IconMetrics.sizes.firstIndex(of: list.iconSide) ?? 1) + steps
        return IconMetrics.sizes.indices.contains(index) ? IconMetrics.sizes[index] : nil
    }

    private func changeIconSize(by steps: Int) {
        guard let size = iconSize(steps) else { return }
        if FolderViews.isOn {
            list.iconSide = size
            rememberView(active)
            return
        }
        UserDefaults.standard.set(Double(size), forKey: Self.iconSizeKey)
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }

    // MARK: Tabs and focus

    /// The plus button in the tab bar.
    override func newWindowForTab(_ sender: Any?) { onOpenInTabs?([folder]) }

    /// Closes the window with all its tabs.
    @objc func closeAllTabs(_ sender: Any?) {
        for tab in window?.tabGroup?.windows ?? [window].compactMap(\.self) { tab.performClose(sender) }
    }

    @objc func focusFiles() { window?.makeFirstResponder(list.activeView) }

    private func parent(of url: URL) -> URL? {
        let path = url.standardizedFileURL
        return path.path == "/" || CloudDrives.isTop(path) ? nil : path.deletingLastPathComponent()
    }

    private func leaveMissingFolder(_ pane: Pane) {
        var candidate = pane.history.current
        while let parent = parent(of: candidate) {
            candidate = parent
            if FileManager.default.fileExists(atPath: candidate.path) { break }
        }
        // Photos, the trash or the drives may cover the files. They stay.
        if pane.history.visit(candidate) { show(pane) }
    }

    /// A disconnected drive leaves an empty folder behind, which nobody should take for the drive.
    @objc private func leaveMissingDrives() {
        for pane in panes {
            if let name = CloudDrives.missingDrive(for: pane.history.current), !CloudDrives.shared.connecting.contains(name), pane.history.visit(.homeDirectory) { show(pane) }
        }
    }

    private func show(_ pane: Pane, selecting child: URL? = nil) {
        let url = pane.history.current
        if let name = CloudDrives.missingDrive(for: url) {
            // Going back to a drive connects it again.
            Task {
                let folder = await CloudDrives.shared.connect(name, window: window)
                guard pane.history.current == url else { return }
                if folder != nil || pane.history.visit(.homeDirectory) { show(pane, selecting: child) }
            }
            return
        }
        RecentFolders.add(url)
        if FolderViews.isOn {
            let look = view(for: url)
            pane.list.adoptOrder(look.key, ascending: look.isAscending, sortingNow: false)
        }
        pane.list.show(url, selecting: child)
        // Only now, so the old folder doesn't flash up in the view of the new one.
        if FolderViews.isOn { adoptView(pane, sortingNow: false) }
        if pane === active { paneChanged() } else { updateHeaders() }
    }

    private func updateBackForward() {
        backForwardItem?.subitems.first?.isEnabled = history.canGoBack || isCovered
        backForwardItem?.subitems.last?.isEnabled = history.canGoForward && !isCovered
    }

    /// What still makes sense while the photo library or the network covers the files.
    private static let alwaysPossible: Set<Selector> = [
        #selector(goBack(_:)), #selector(goToPlace(_:)), #selector(closeAllTabs(_:)), #selector(newWindowForTab(_:)),
        #selector(connectCloud(_:)), #selector(connectToServer(_:)), #selector(showPhotos(_:)),
        #selector(showTrash(_:)), #selector(showDrives(_:)), #selector(toggleFolderTree(_:)),
    ]

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if isCovered, item.action.map(Self.alwaysPossible.contains) != true { return false }
        switch item.action {
        case #selector(goBack(_:)): return history.canGoBack || isCovered
        case #selector(openShelf(_:)): item.isHidden = !Settings.shows(Settings.shelf); return !item.isHidden
        case #selector(showPhotos(_:)): item.isHidden = !Settings.shows(Settings.photos)
        case #selector(showTrash(_:)): item.isHidden = !Settings.shows(Settings.trash)
        case #selector(showDrives(_:)): item.isHidden = !Settings.shows(Settings.drives)
        case #selector(toggleFolderTree(_:)): item.state = Settings.showsTree ? .on : .off
        case #selector(goForward(_:)): return history.canGoForward
        case #selector(goUp(_:)): return parent(of: history.current) != nil
        case #selector(paste(_:)), #selector(pasteMoving(_:)): return NSPasteboard.forFiles.hasFiles
        case #selector(toggleHiddenFiles(_:)):
            item.title = text(list.showsHiddenFiles ? "Hide Hidden Files" : "Show Hidden Files")
            return true
        case #selector(openHistory(_:)): item.isHidden = !Settings.keepsHistory
        case #selector(compareFolders(_:)): item.isHidden = !Settings.shows(Settings.compare)
        case #selector(toggleTwoPanes(_:)): item.state = panes.count > 1 ? .on : .off
        case #selector(copyToOtherPane(_:)), #selector(moveToOtherPane(_:)): return panes.count > 1 && !list.selectedItems.isEmpty
        case #selector(showAsIcons(_:)): item.state = list.mode == .icons ? .on : .off
        case #selector(showAsList(_:)): item.state = list.mode == .list ? .on : .off
        case #selector(showAsColumns(_:)): item.state = list.mode == .columns ? .on : .off
        case #selector(largerIcons(_:)): item.title = text("Larger Icons"); return list.mode == .icons && iconSize(1) != nil
        case #selector(smallerIcons(_:)): item.title = text("Smaller Icons"); return list.mode == .icons && iconSize(-1) != nil
        default: break
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        for pane in panes { pane.list.stop() }
        drawer.sizes.stop()
        drawer.compare.stop()
        onClose?(self)
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator, Self.backForward, .flexibleSpace, Self.viewSwitch, Self.newFolderItem, Self.splitButton, Self.compareButton, Self.drawerButton, Self.searchItem]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar inserted: Bool
    ) -> NSToolbarItem? {
        if identifier == Self.splitButton {
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = text("Two Panes")
            item.isBordered = true
            item.target = self
            item.action = #selector(toggleTwoPanes(_:))
            splitItem = item
            updateSplitButton()
            return item
        }
        if identifier == Self.compareButton {
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = text("Compare")
            item.toolTip = text("Compare Both Folders")
            item.image = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: text("Compare Both Folders"))
            item.isBordered = true
            item.target = self
            item.action = #selector(compareFolders(_:))
            item.isHidden = true
            compareItem = item
            return item
        }
        if identifier == Self.drawerButton {
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.image = NSImage(systemSymbolName: "rectangle.bottomthird.inset.filled", accessibilityDescription: text("Tools"))
            item.label = text("Tools")
            item.toolTip = text("Tools")
            item.isBordered = true
            item.target = self
            item.action = #selector(toggleDrawer(_:))
            return item
        }
        if identifier == Self.newFolderItem {
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.image = NSImage(systemSymbolName: "folder.badge.plus", accessibilityDescription: text("New Folder"))
            item.label = text("New Folder")
            item.toolTip = text("New Folder")
            item.isBordered = true
            item.target = self
            item.action = #selector(newFolder(_:))
            return item
        }
        if identifier == Self.searchItem {
            let item = NSSearchToolbarItem(itemIdentifier: identifier)
            item.label = text("Filter")
            item.toolTip = text("Filter")
            item.searchField.placeholderString = text("Filter this folder")
            item.searchField.delegate = self
            item.preferredWidthForSearchField = 200
            item.searchField.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
            item.resignsFirstResponderWithCancel = true
            filterItem = item
            return item
        }
        if identifier == Self.viewSwitch {
            let labels = ViewMode.allCases.map(\.title)
            let images = zip(ViewMode.allCases.map(\.symbol), labels).compactMap { NSImage(systemSymbolName: $0, accessibilityDescription: $1) }
            let group = NSToolbarItemGroup(
                itemIdentifier: identifier, images: images, selectionMode: .selectOne,
                labels: labels, target: self, action: #selector(viewSwitchPressed(_:))
            )
            group.label = text("View")
            for (item, label) in zip(group.subitems, labels) { item.toolTip = label }
            group.selectedIndex = list.mode.index
            viewSwitchItem = group
            return group
        }
        guard identifier == Self.backForward else { return nil }
        let images = ["chevron.left", "chevron.right"].compactMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        let labels = [text("Back"), text("Forward")]
        let group = NSToolbarItemGroup(
            itemIdentifier: identifier, images: images, selectionMode: .momentary,
            labels: labels, target: self, action: #selector(backForwardPressed(_:))
        )
        group.isNavigational = true
        group.label = labels.joined(separator: "/")
        group.autovalidates = false
        for (item, label) in zip(group.subitems, labels) {
            item.autovalidates = false
            item.toolTip = label
        }
        backForwardItem = group
        updateBackForward()
        return group
    }

    @objc private func viewSwitchPressed(_ sender: NSToolbarItemGroup) {
        setViewMode(ViewMode.allCases[sender.selectedIndex])
    }

    @objc private func backForwardPressed(_ sender: NSToolbarItemGroup) {
        if sender.selectedIndex == 0 { goBack(sender) } else { goForward(sender) }
    }
}
