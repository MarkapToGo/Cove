import AppKit
import CoveCore

/// Favorites and locations, like Finder's sidebar.
final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    private final class Section: NSObject {
        let part: Settings.Part
        var places: [Place] = []
        init(_ part: Settings.Part) { self.part = part }
    }

    private final class Place: NSObject {
        var info: PlaceInfo
        /// The folders inside, once it was unfolded in the tree.
        var branches: [Place]?
        weak var parent: Place?
        init(_ info: PlaceInfo, in parent: Place? = nil) { self.info = info; self.parent = parent }
        var root: Place { parent?.root ?? self }
    }

    nonisolated struct PlaceInfo: Sendable, Equatable {
        let title: String
        let url: URL
        let symbol: String
        var canEject = false
        var kind = Kind.folder
        /// Shows how full it is.
        var isDisk = false
        var isConnecting = false
        /// Stays the same when the drive is plugged in again. Nil if its icon can't be chosen.
        var driveID: String?
        var iconChoice: String?
        var volume: String?
        /// Stays the same as long as it is the same place, for the order and for hiding it.
        var id: String { volume.map { "volume:" + $0 } ?? (url.isFileURL ? url.path : url.absoluteString) }
    }

    nonisolated enum Kind: Sendable, Equatable {
        case folder
        /// A favorite, which the user can move and remove.
        case own
        /// One of the folders used lately.
        case recent
        case airDrop, network, photos, drives, trash
        /// A search that was kept.
        case search(String)
        case cloudDrive(name: String, isConnected: Bool)
    }

    var onSelect: ((URL) -> Void)?
    var onOpenInTab: ((URL) -> Void)?
    /// The keyboard goes back to the files.
    var onLeave: ((_ withTab: Bool) -> Void)?
    var onAirDrop: ((_ files: [URL]) -> Void)?
    var onNetwork: (() -> Void)?
    var onServer: (() -> Void)?
    var onPhotos: (() -> Void)?
    var onTrash: (() -> Void)?
    var onDrives: (() -> Void)?
    var onConnectCloud: (() -> Void)?
    var onAddFolder: (() -> Void)?
    var onSearch: ((SavedSearch) -> Void)?
    private let dropRules = DropRules()

    /// Always at the bottom, however far the places are scrolled.
    let shelf = ShelfViewController()
    private let outline = KeyOutlineView()
    /// Only there while a new version waits.
    let update = NSButton()
    private var updateHeight: NSLayoutConstraint?
    private let favorites = Section(.favorites), recents = Section(.recents), searches = Section(.searches), locations = Section(.locations)
    /// Those on screen, in the user's order.
    private var sections: [Section] = []
    private var current: URL?
    /// The photo library or the network is on screen instead of a folder.
    /// The kept search that is on screen, by its id.
    var search: String? { didSet { if search != oldValue { markCurrent(current ?? .homeDirectory) } } }
    var covering: Kind? { didSet { if covering != oldValue { markCurrent(current ?? .homeDirectory) } } }
    private(set) var spaces: [URL: DiskSpace] = [:]
    private var isMarking = false
    /// Folders can be unfolded here.
    private(set) var isTree = false

    override func loadView() {
        let column = NSTableColumn(identifier: .init("place"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.rowSizeStyle = .custom
        outline.floatsGroupRows = false
        outline.indentationPerLevel = 0
        outline.dataSource = self
        outline.delegate = self
        outline.setAccessibilityLabel(text("Sidebar"))
        outline.registerForDraggedTypes([.fileURL, Self.favorite, Self.location, Self.section])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        outline.setDraggingSourceOperationMask([], forLocal: false)
        // Up and down change the place. Tab, Return and right go on to the files.
        outline.onKey = { [weak self] event in
            guard [48, 36, 76, 124].contains(event.keyCode), event.modifierFlags.isDisjoint(with: [.command, .option, .control]) else { return false }
            if let self, [36, 76].contains(event.keyCode), let place = outline.item(atRow: outline.selectedRow) as? Place, !place.info.leadsSomewhere {
                choose(place)
                return true
            }
            // In the tree, right unfolds first.
            if let self, event.keyCode == 124, let place = outline.item(atRow: outline.selectedRow) as? Place, outline.isExpandable(place), !outline.isItemExpanded(place) { return false }
            self?.onLeave?(event.keyCode == 48)
            return true
        }

        let scroll = SlimScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        view = NSView()
        addChild(shelf)
        update.bezelStyle = .accessoryBarAction
        update.controlSize = .small
        update.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)
        update.imagePosition = .imageLeading
        update.contentTintColor = .controlAccentColor
        update.target = Updater.shared
        update.action = #selector(Updater.restart(_:))
        update.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let updateHeight = update.heightAnchor.constraint(equalToConstant: 0)
        self.updateHeight = updateHeight
        for part in [scroll, update, shelf.view] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
            let edge: CGFloat = part === update ? 10 : 0
            part.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: edge).isActive = true
            part.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -edge).isActive = true
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor), scroll.bottomAnchor.constraint(equalTo: update.topAnchor),
            update.bottomAnchor.constraint(equalTo: shelf.view.topAnchor), updateHeight,
            shelf.view.bottomAnchor.constraint(equalTo: view.bottomAnchor), scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            center.addObserver(self, selector: #selector(volumesChanged), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(volumesChanged), name: .settingsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(volumesChanged), name: CloudDrives.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(recentsChanged), name: RecentFolders.changed, object: nil)
        for name in [FileChanges.didFinish, NSApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(measureDisks), name: name, object: nil)
        }
        for name in [FileChanges.didFinish, NSApplication.didBecomeActiveNotification, .settingsChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(refreshTree), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(showUpdate), name: Updater.changed, object: nil)
        showUpdate()
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu
        loadPlaces()
    }

    @objc private func showUpdate() {
        guard case .ready(let version) = Updater.shared.state else { updateHeight?.constant = 0; update.isHidden = true; return }
        update.title = text("Update to %@", version)
        update.toolTip = text("Or simply quit. The new version is there the next time you open Cove.")
        update.isHidden = false
        updateHeight?.constant = 24
    }

    @objc private func volumesChanged() { loadPlaces() }

    /// A moment later, so nothing moves while someone clicks from folder to folder.
    @objc private func recentsChanged() {
        guard Settings.showsRecents else { return }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(volumesChanged), object: nil)
        perform(#selector(volumesChanged), with: nil, afterDelay: 2)
    }

    private var loads = 0

    private func loadPlaces() {
        loads += 1
        let mine = loads, connecting = CloudDrives.shared.connecting
        shelf.isOn = Settings.shows(Settings.shelf)
        Task {
            defer { measureDisks() }
            let use = Settings.showsRecents ? RecentFolders.use : nil, old = recents.places.map(\.info)
            let (top, middle, bottom) = await Background.run { () -> ([PlaceInfo], [PlaceInfo], [PlaceInfo]) in
                let top = Self.readFavorites(), bottom = Self.locations(connecting: connecting).filter { Settings.showsLocation($0.id) }
                let middle = use.map { Self.readRecents($0, besides: top + bottom, before: old) } ?? []
                return (top, middle, bottom)
            }
            // An older look at the disks can take longer than a newer one.
            guard mine == loads else { return }
            let isTree = Settings.showsTree, kept = Self.readSearches()
            let sections = Settings.parts.compactMap { part in [favorites, searches, recents, locations].first { $0.part == part } }.filter { ($0 !== recents || !middle.isEmpty) && ($0 !== searches || !kept.isEmpty) }
            guard isTree != self.isTree || sections != self.sections || kept != searches.places.map(\.info) || middle != recents.places.map(\.info) || top != favorites.places.map(\.info) || bottom != locations.places.map(\.info) else { return }
            isMarking = true
            if self.isTree, !isTree {
                for place in sections.flatMap(\.places) { outline.collapseItem(place, collapseChildren: true); place.branches = nil }
            }
            self.isTree = isTree
            outline.treeStep = isTree ? 14 : 0
            favorites.places = Self.merge(top, into: favorites.places)
            recents.places = Self.merge(middle, into: recents.places)
            searches.places = Self.merge(kept, into: searches.places)
            locations.places = Self.merge(bottom, into: locations.places)
            self.sections = sections
            outline.reloadData()
            for section in sections { outline.expandItem(section) }
            isMarking = false
            if let current { markCurrent(current) }
        }
    }

    /// Keeps the places that are still there, so what was unfolded stays unfolded.
    private static func merge(_ infos: [PlaceInfo], into old: [Place], of parent: Place? = nil) -> [Place] {
        let known = Dictionary(old.map { ($0.info.url, $0) }, uniquingKeysWith: { first, _ in first })
        return infos.map { info in
            guard let place = known[info.url] else { return Place(info, in: parent) }
            place.info = info
            return place
        }
    }

    // MARK: The tree

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let place = notification.userInfo?["NSObject"] as? Place, place.branches == nil else { return }
        Task { await loadBranches(of: place) }
    }

    private func loadBranches(of place: Place) async {
        let url = place.info.url, hidden = UserDefaults.standard.bool(forKey: Settings.hiddenFiles)
        let found = await Background.run {
            ((try? DirectoryReader.read(url, includeHidden: hidden)) ?? []).filter(\.isFolder)
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                .map { PlaceInfo(title: $0.name, url: $0.url, symbol: "folder") }
        }
        guard isTree, place.branches == nil || place.branches?.map(\.info) != found else { return }
        place.branches = Self.merge(found, into: place.branches ?? [], of: place)
        isMarking = true
        outline.reloadItem(place, reloadChildren: true)
        isMarking = false
        if let current { markCurrent(current) }
    }

    /// Looks again at what is unfolded. What is folded up is read when it is needed.
    @objc private func refreshTree() {
        guard isTree else { return }
        var open: [Place] = []
        func visit(_ places: [Place]) {
            for place in places where place.branches != nil {
                // An empty one can't be unfolded, so it is looked at too.
                if outline.isItemExpanded(place) || place.branches?.isEmpty == true { open.append(place); visit(place.branches ?? []) } else { place.branches = nil }
            }
        }
        visit(sections.flatMap(\.places))
        Task { for place in open { await loadBranches(of: place) } }
    }

    @objc private func treePressed(_ sender: Any?) { NSApp.sendAction(#selector(BrowserWindowController.toggleFolderTree(_:)), to: view.window?.windowController, from: sender) }

    nonisolated private static func readFavorites() -> [PlaceInfo] {
        let symbols = Dictionary(uniqueKeysWithValues: zip(Settings.standardFavorites.map(\.path), [Self.applications, "menubar.dock.rectangle", "document", "arrow.down.circle", "photo", "music.note", "film"]))
        return Settings.favorites.filter { FileManager.default.fileExists(atPath: $0.path) }
            .map { PlaceInfo(title: title($0), url: $0, symbol: symbols[$0.path] ?? "folder", kind: .own) }
    }

    nonisolated private static func readSearches() -> [PlaceInfo] {
        Settings.searches.map { PlaceInfo(title: $0.name, url: URL(string: "cove-search:" + $0.id) ?? URL(filePath: $0.folder), symbol: "magnifyingglass", kind: .search($0.id)) }
    }

    /// The folders used most and last, without those that are in the sidebar anyway.
    nonisolated private static func readRecents(_ use: FolderUse, besides others: [PlaceInfo], before old: [PlaceInfo]) -> [PlaceInfo] {
        let known = Set(others.map { $0.url.standardizedFileURL.path }), home = URL.homeDirectory.path
        let best = use.best(5) { path in
            var isFolder: ObjCBool = false
            return !known.contains(path) && path != home && path != "/" && FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
        }
        // What is there already stays where it is, so the list doesn't jump around. New ones come on top.
        let staying = old.map(\.url.path).filter(best.contains)
        let urls = (best.filter { !staying.contains($0) } + staying).map { URL(filePath: $0, directoryHint: .isDirectory) }
        let titles = urls.map(title)
        return zip(urls, titles).map { url, name in
            // Two with the same name say where they are.
            let isTwice = titles.count { $0 == name } > 1
            return PlaceInfo(title: isTwice ? "\(name) – \(title(url.deletingLastPathComponent()))" : name, url: url, symbol: "clock", kind: .recent)
        }
    }

    nonisolated private static let photosTitle = Bundle.main.localizedString(forKey: "Photo Library", value: nil, table: nil)
    nonisolated private static let networkTitle = Bundle.main.localizedString(forKey: "Network", value: nil, table: nil)

    nonisolated private static let drivesTitle = Bundle.main.localizedString(forKey: "Drives", value: nil, table: nil)
    nonisolated private static let trashTitle = Bundle.main.localizedString(forKey: "Trash", value: nil, table: nil)

    /// Everything with a size of its own, for the page about them. Cloud drives come last.
    nonisolated static func drives(connecting: Set<String>) -> [PlaceInfo] {
        let all = locations(connecting: connecting).filter { $0.isDisk || $0.isCloudDrive }
        return all.filter { !$0.isCloudDrive } + all.filter(\.isCloudDrive)
    }

    /// Looks at the disks in the background and moves only the bars.
    @objc private func measureDisks() {
        let disks = Settings.shows(Settings.diskSpace) ? locations.places.filter(\.info.isDisk).map(\.info.url) : []
        Task {
            let found = await Background.run { Dictionary(uniqueKeysWithValues: Set(disks).compactMap { url in DiskSpace.of(url).map { (url, $0) } }) }
            guard found != spaces else { return }
            let resized = Set(found.keys).symmetricDifference(spaces.keys)
            spaces = found
            var rows = IndexSet()
            for place in locations.places {
                let row = outline.row(forItem: place)
                guard row >= 0 else { continue }
                if resized.contains(place.info.url) { rows.insert(row) }
                (outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? PlaceCell)?.show(found[place.info.url])
            }
            outline.noteHeightOfRows(withIndexesChanged: rows)
        }
    }

    /// Every location in the user's order, the hidden ones too.
    nonisolated static func locations(connecting: Set<String>) -> [PlaceInfo] { Settings.arranged(readLocations(connecting: connecting)) }

    nonisolated private static func readLocations(connecting: Set<String>) -> [PlaceInfo] {
        let files = FileManager.default
        var places: [PlaceInfo] = []
        if Settings.shows(Settings.airDrop) { places.append(PlaceInfo(title: "AirDrop", url: URL(string: "cove:airdrop")!, symbol: "airplay.audio", kind: .airDrop)) }
        if Settings.shows(Settings.photos) { places.append(PlaceInfo(title: photosTitle, url: URL(string: "cove:photos")!, symbol: "photo.on.rectangle.angled", kind: .photos)) }
        let library = URL.homeDirectory.appending(path: "Library", directoryHint: .isDirectory)
        let iCloud = library.appending(path: "Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory)
        if files.fileExists(atPath: iCloud.path) {
            places.append(PlaceInfo(title: "iCloud Drive", url: iCloud, symbol: "icloud"))
        }
        let clouds = (try? files.contentsOfDirectory(
            at: library.appending(path: "CloudStorage", directoryHint: .isDirectory),
            includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        )) ?? []
        // iCloud also keeps an entry here, but it is already listed above.
        places += clouds.filter { !$0.lastPathComponent.hasPrefix("iCloudDrive") }.map { PlaceInfo(title: title($0), url: $0, symbol: Logo.name(for: $0.lastPathComponent)) }
        // Older versions of these apps keep their folder in the home folder. A link there leads to one listed above.
        for name in ["Dropbox", "Google Drive", "OneDrive", "Nextcloud", "MEGA", "pCloud Drive"] where !clouds.contains(where: { $0.lastPathComponent.hasPrefix(name.replacing(" ", with: "")) }) {
            let folder = URL.homeDirectory.appending(path: name, directoryHint: .isDirectory)
            if files.fileExists(atPath: folder.path) { places.append(PlaceInfo(title: name, url: folder, symbol: Logo.name(for: name))) }
        }
        if let rclone = CloudDrives.rclone {
            places += CloudDrives.saved.map { drive in
                PlaceInfo(
                    title: drive.name, url: rclone.folder(drive.name), symbol: drive.isEncrypted ? "lock.icloud" : Logo.name(for: drive.service.isEmpty ? drive.name : drive.service),
                    kind: .cloudDrive(name: drive.name, isConnected: rclone.isConnected(drive.name)), isDisk: rclone.isConnected(drive.name),
                    isConnecting: connecting.contains(drive.name)
                )
            }
        }
        places.append(PlaceInfo(title: title(.homeDirectory), url: .homeDirectory, symbol: "house"))

        if Settings.shows(Settings.drives) { places.append(PlaceInfo(title: drivesTitle, url: URL(string: "cove:drives")!, symbol: "externaldrive.connected.to.line.below", kind: .drives)) }
        let keys: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeIsInternalKey, .volumeIsLocalKey, .volumeIsBrowsableKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsRootFileSystemKey, .volumeUUIDStringKey, .volumeTotalCapacityKey]
        for url in files.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: .skipHiddenVolumes) ?? [] where !CloudDrives.holds(url) {
            guard let values = try? url.resourceValues(forKeys: keys), values.volumeIsBrowsable != false else { continue }
            let showsKind = values.volumeIsLocal != false && Settings.shows(Settings.driveIcons)
            // Some formats have no number of their own.
            let volume = values.volumeUUIDString ?? "\(values.volumeLocalizedName ?? url.lastPathComponent) \(values.volumeTotalCapacity ?? 0)"
            let id = showsKind ? volume : nil
            let choice = id.flatMap(Settings.driveChoice), kind = showsKind ? DriveKind.of(url) : nil
            let symbol = values.volumeIsLocal == false ? "network" : choice ?? kind.map(Glyph.symbol) ?? (values.volumeIsInternal == true ? "internaldrive" : "externaldrive")
            let canEject = values.volumeIsRootFileSystem != true
                && (values.volumeIsEjectable == true || values.volumeIsRemovable == true || values.volumeIsInternal != true)
            places.append(PlaceInfo(title: values.volumeLocalizedName ?? url.lastPathComponent, url: url, symbol: symbol, canEject: canEject, isDisk: true, driveID: id, iconChoice: choice, volume: volume))
        }
        if Settings.shows(Settings.network) { places.append(PlaceInfo(title: networkTitle, url: URL(string: "cove:network")!, symbol: "network", kind: .network)) }
        if Settings.shows(Settings.trash) { places.append(PlaceInfo(title: trashTitle, url: URL(string: "cove:trash")!, symbol: "trash", kind: .trash)) }
        return places
    }

    nonisolated private static func title(_ url: URL) -> String {
        (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName ?? url.lastPathComponent
    }

    /// Highlights the place that is being shown, or nothing if it is not in the sidebar.
    func markCurrent(_ url: URL) {
        current = url
        isMarking = true
        defer { isMarking = false }
        let path = url.standardizedFileURL.path
        func matches(_ row: Int) -> Bool {
            guard let place = outline.item(atRow: row) as? Place else { return false }
            if let search, covering == nil { return place.info.kind == .search(search) }
            return covering != nil ? place.info.kind == covering : place.info.isPlace && place.info.url.standardizedFileURL.path == path
        }
        // A folder can be in the tree twice. The one that was clicked stays the highlighted one.
        if outline.selectedRow >= 0, matches(outline.selectedRow) { return }
        let row = (0..<outline.numberOfRows).first(where: matches) ?? -1
        if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false) } else { outline.deselectAll(nil) }
    }

    /// For quick jump.
    var places: [(String, URL)] { (sections.flatMap(\.places)).filter(\.info.isPlace).map { ($0.info.title, $0.info.url) } }

    func takeFocus() -> Bool {
        guard !view.isHiddenOrHasHiddenAncestor, view.frame.width > 1 else { return false }
        return view.window?.makeFirstResponder(outline) == true
    }

    // MARK: Ejecting disks and right-click

    func menuNeedsUpdate(_ menu: NSMenu) { fill(menu, row: outline.clickedRow) }

    func fill(_ menu: NSMenu, row: Int) {
        menu.removeAllItems()
        if let section = outline.item(atRow: row) as? Section, let index = sections.firstIndex(of: section) {
            var items: [(String, Selector)] = section === favorites ? [("Add Folder…", #selector(addFolder(_:))), ("Restore Default Favorites", #selector(restoreFavorites(_:)))] : []
            if section === recents { items.append(("Hide in Sidebar", #selector(hideRecents(_:)))) }
            if index > 0 { items.append(("Move Up", #selector(moveSectionUp(_:)))) }
            if index < sections.count - 1 { items.append(("Move Down", #selector(moveSectionDown(_:)))) }
            for (title, action) in items {
                let item = menu.addItem(withTitle: text(title), action: action, keyEquivalent: "")
                item.target = self
                item.representedObject = section
                item.showIcon(for: title)
            }
            return
        }
        guard let place = outline.item(atRow: row) as? Place else { return }
        func add(_ title: String, _ action: Selector) {
            let item = menu.addItem(withTitle: text(title), action: action, keyEquivalent: "")
            item.target = self
            item.showIcon(for: title)
            item.representedObject = place
        }
        if place.info.isPlace { add("Open in New Tab", #selector(openPlaceInTab(_:))) }
        if case .cloudDrive(_, let isConnected) = place.info.kind {
            if isConnected { add("Disconnect", #selector(ejectPlace(_:))) } else { add("Connect", #selector(connectPlace(_:))) }
            add("Remove from Sidebar", #selector(removePlace(_:)))
        }
        if place.info.canEject { add("Eject", #selector(ejectPlace(_:))) }
        if place.info.kind == .own { add("Remove from Sidebar", #selector(removePlace(_:))) }
        if place.info.kind == .recent {
            add("Add to Favorites", #selector(keepRecent(_:)))
            add("Remove from This List", #selector(removePlace(_:)))
        }
        if case .search(let id) = place.info.kind, let index = Settings.searches.firstIndex(where: { $0.id == id }) {
            add("Rename…", #selector(renameSearch(_:)))
            if index > 0 { add("Move Up", #selector(moveSearchUp(_:))) }
            if index < Settings.searches.count - 1 { add("Move Down", #selector(moveSearchDown(_:))) }
            add("Remove from Sidebar", #selector(removePlace(_:)))
        }
        if locations.places.contains(place), !place.info.isCloudDrive { add("Hide in Sidebar", #selector(hidePlace(_:))) }
        if let id = place.info.driveID {
            let item = menu.addItem(withTitle: text("Drive Icon"), action: nil, keyEquivalent: "")
            item.showIcon(for: "Drive Icon")
            item.submenu = iconMenu(id, choice: place.info.iconChoice)
        }
    }

    private final class IconChoice: NSObject {
        let drive: String, symbol: String?
        init(_ drive: String, _ symbol: String?) { self.drive = drive; self.symbol = symbol }
    }

    private func iconMenu(_ drive: String, choice: String?) -> NSMenu {
        let menu = NSMenu()
        // Two styles. The first shows the parts themselves and is what Cove uses by itself. The second has the shape of Apple's drives.
        let parts = [("NVMe Drive", Glyph.nvmePart.rawValue), ("SSD", Glyph.ssdPart.rawValue), ("Hard Disk", Glyph.hardDiskPart.rawValue), ("USB Stick", Glyph.stickPart.rawValue), ("Memory Card", "sdcard")]
        let plain = [("Drive", "externaldrive"), ("NVMe Drive", Glyph.nvme.rawValue), ("SSD", Glyph.ssd.rawValue), ("Hard Disk", Glyph.hardDisk.rawValue), ("USB Stick", Glyph.stick.rawValue)]
        for (index, (title, symbol)) in ([("Automatic", nil)] + parts + plain as [(String, String?)]).enumerated() {
            if index == 1 || index == 1 + parts.count { menu.addItem(.separator()) }
            let item = menu.addItem(withTitle: text(title), action: #selector(chooseIcon(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = IconChoice(drive, symbol)
            item.state = symbol == choice ? .on : .off
            if let symbol {
                // The pictures are what this menu is about, so they show even if menu icons are switched off.
                item.image = Glyph.image(symbol)
                item.keepImageVisible()
            }
        }
        return menu
    }

    @objc private func chooseIcon(_ sender: NSMenuItem) {
        if let choice = sender.representedObject as? IconChoice { Settings.setDriveChoice(choice.symbol, for: choice.drive) }
    }

    @objc private func openPlaceInTab(_ sender: NSMenuItem) { if let place = sender.representedObject as? Place { onOpenInTab?(place.info.url) } }

    @objc private func removePlace(_ sender: NSMenuItem) {
        guard let place = sender.representedObject as? Place else { return }
        if case .cloudDrive(let name, _) = place.info.kind { Task { await CloudDrives.shared.remove(name, window: view.window) }; return }
        if case .search(let id) = place.info.kind { Settings.searches.removeAll { $0.id == id }; return }
        if place.info.kind == .recent { RecentFolders.forget(place.info.url); loadPlaces(); return }
        Settings.favorites.removeAll { $0.path == place.info.url.path }
    }

    private func moveSearch(_ sender: NSMenuItem, by step: Int) {
        guard let place = sender.representedObject as? Place, case .search(let id) = place.info.kind, let index = Settings.searches.firstIndex(where: { $0.id == id }), Settings.searches.indices.contains(index + step) else { return }
        Settings.searches.swapAt(index, index + step)
    }
    @objc private func moveSearchUp(_ sender: NSMenuItem) { moveSearch(sender, by: -1) }
    @objc private func moveSearchDown(_ sender: NSMenuItem) { moveSearch(sender, by: 1) }
    @objc private func renameSearch(_ sender: NSMenuItem) {
        guard let place = sender.representedObject as? Place, case .search(let id) = place.info.kind else { return }
        Task {
            guard let name = await SavedSearch.askForName(place.info.title, title: text("Rename the Search"), button: text("Rename"), window: view.window),
                  let index = Settings.searches.firstIndex(where: { $0.id == id }) else { return }
            Settings.searches[index].name = name
        }
    }

    @objc private func keepRecent(_ sender: NSMenuItem) { if let place = sender.representedObject as? Place { Settings.insertFavorites([place.info.url], before: nil) } }
    /// It comes back in the settings.
    @objc private func hidePlace(_ sender: NSMenuItem) { if let place = sender.representedObject as? Place { Settings.showLocation(place.info.id, false) } }
    @objc private func hideRecents(_ sender: Any?) {
        UserDefaults.standard.set(false, forKey: Settings.recents)
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }

    @objc private func moveSectionUp(_ sender: NSMenuItem) { if let section = sender.representedObject as? Section, let index = sections.firstIndex(of: section) { move(section, to: index - 1) } }
    @objc private func moveSectionDown(_ sender: NSMenuItem) { if let section = sender.representedObject as? Section, let index = sections.firstIndex(of: section) { move(section, to: index + 2) } }

    /// To the gap before the section with this number.
    private func move(_ section: Section, to index: Int) {
        let next = sections.indices.contains(index) ? sections[index].part.rawValue : nil
        Settings.parts = Order.move(section.part.rawValue, before: next, in: Settings.parts.map(\.rawValue)).compactMap(Settings.Part.init)
    }

    @objc private func connectPlace(_ sender: NSMenuItem) { if let place = sender.representedObject as? Place { choose(place) } }

    /// The plus beside "Locations".
    @objc func showAddMenu(_ sender: NSButton) {
        if outline.item(atRow: outline.row(for: sender)) as? Section === favorites { onAddFolder?(); return }
        let menu = NSMenu()
        for (title, action) in [("Connect Cloud Storage…", #selector(connectCloud(_:))), ("Connect to Server…", #selector(connectServer(_:)))] {
            let item = menu.addItem(withTitle: text(title), action: action, keyEquivalent: "")
            item.target = self
            item.showIcon(for: title)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    /// Puts back what is missing. Folders of the user's own stay.
    @objc private func restoreFavorites(_ sender: Any?) { Settings.restoreFavorites() }

    @objc private func connectCloud(_ sender: Any?) { onConnectCloud?() }
    @objc private func connectServer(_ sender: Any?) { onServer?() }
    @objc private func addFolder(_ sender: Any?) { onAddFolder?() }

    /// A click on a place.
    private func choose(_ place: Place) { choose(place.info) }

    func choose(_ info: PlaceInfo) {
        switch info.kind {
        case .folder, .own, .recent: onSelect?(info.url)
        case .trash: onTrash?()
        case .drives: onDrives?()
        case .airDrop: onAirDrop?([])
        case .network: onNetwork?()
        case .photos: onPhotos?()
        case .search(let id): if let search = Settings.searches.first(where: { $0.id == id }) { onSearch?(search) }
        case .cloudDrive(let name, let isConnected):
            if isConnected { onSelect?(info.url); return }
            Task { if let folder = await CloudDrives.shared.connect(name, window: view.window) { onSelect?(folder) } }
        }
    }

    @objc private func ejectPlace(_ sender: NSMenuItem) { if let place = sender.representedObject as? Place { eject(place.info) } }

    @objc private func ejectPressed(_ sender: NSButton) {
        if let place = outline.item(atRow: outline.row(for: sender)) as? Place { eject(place.info) }
    }

    func eject(_ place: PlaceInfo) {
        if case .cloudDrive(let name, _) = place.kind {
            Task { await CloudDrives.shared.disconnect(name, window: view.window) }
            return
        }
        let url = place.url
        Task {
            guard await FileChanges.shared.confirm(
                text("Eject “%@”?", place.title), text("Its files are not available until you connect it again."),
                yes: text("Eject"), no: text("Cancel"), window: view.window
            ) else { return }
            // Nil means it worked. A disk that is in use refuses, and macOS says why.
            let problem = await Background.run { () -> String? in
                do { try FileOperations.eject(url); return nil } catch { return error.localizedDescription }
            }
            guard let problem else { return }
            let alert = NSAlert()
            alert.messageText = text("“%@” could not be ejected.", place.title)
            alert.informativeText = problem
            if let window = view.window { await alert.beginSheetModal(for: window) } else { alert.runModal() }
        }
    }

    // MARK: Arranging the sidebar

    private static let favorite = NSPasteboard.PasteboardType("app.cove.favorite"), location = NSPasteboard.PasteboardType("app.cove.location"), section = NSPasteboard.PasteboardType("app.cove.section")

    func outlineView(_ view: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        let writer = NSPasteboardItem()
        if let section = item as? Section { writer.setString(section.part.rawValue, forType: Self.section); return writer }
        guard let place = item as? Place else { return nil }
        if place.info.kind == .own { writer.setString(place.info.url.path, forType: Self.favorite) }
        else if locations.places.contains(place) { writer.setString(place.info.id, forType: Self.location) }
        else { return nil }
        return writer
    }

    /// A section goes before or behind the one it is held over, whichever moves it.
    private func gap(for section: String, over item: Any?, index: Int) -> Int? {
        guard let from = sections.firstIndex(where: { $0.part.rawValue == section }) else { return nil }
        guard let item else { return index >= 0 ? index : nil }
        guard let over = item as? Section ?? (item as? Place).flatMap({ place in sections.first { $0.places.contains(place.root) } }), let to = sections.firstIndex(of: over) else { return nil }
        return to > from ? to + 1 : to
    }

    /// What would become a favorite if it was dropped between two of them.
    private func arriving(_ info: any NSDraggingInfo) -> (urls: [URL], isMove: Bool) {
        if let path = info.draggingPasteboard.string(forType: Self.favorite) { return ([URL(filePath: path, directoryHint: .isDirectory)], true) }
        let files = info.draggingPasteboard.files
        let areFolders = files.allSatisfy { let values = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]); return values?.isDirectory == true && values?.isPackage != true }
        return (areFolders ? files : [], false)
    }

    // MARK: Dropping files on a place

    func outlineView(_ view: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        if let section = info.draggingPasteboard.string(forType: Self.section) {
            guard let gap = gap(for: section, over: item, index: index) else { return [] }
            view.setDropItem(nil, dropChildIndex: gap)
            return .move
        }
        if info.draggingPasteboard.string(forType: Self.location) != nil {
            if let place = item as? Place, let index = locations.places.firstIndex(of: place) { view.setDropItem(locations, dropChildIndex: index); return .move }
            return item as? Section === locations && index >= 0 ? .move : []
        }
        let isArranging = info.draggingPasteboard.string(forType: Self.favorite) != nil
        if isArranging, let place = item as? Place, let index = favorites.places.firstIndex(of: place) {
            view.setDropItem(favorites, dropChildIndex: index)
            return .move
        }
        if item as? Section === favorites, index >= 0, !arriving(info).urls.isEmpty { return isArranging ? .move : .link }
        guard !isArranging, let place = item as? Place else { return [] }
        // Between two folders of the tree means into the one around them.
        if index != NSOutlineViewDropOnItemIndex { view.setDropItem(place, dropChildIndex: NSOutlineViewDropOnItemIndex) }
        if place.info.kind == .trash { return info.draggingPasteboard.hasFiles ? Self.toTrash(info) : [] }
        if place.info.kind == .airDrop { return info.draggingPasteboard.hasFiles ? .copy : [] }
        guard place.info.isPlace else { return [] }
        return dropRules.operation(for: info, into: place.info.url)
    }

    /// macOS refuses what the source doesn't allow. "Delete" asks the source to do it, so that is only the last choice.
    static func toTrash(_ info: any NSDraggingInfo) -> NSDragOperation { [.generic, .move, .delete].first { info.draggingSourceOperationMask.contains($0) } ?? [] }

    func outlineView(_ view: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        if let name = info.draggingPasteboard.string(forType: Self.section) {
            guard item == nil, index >= 0, let section = sections.first(where: { $0.part.rawValue == name }) else { return false }
            move(section, to: index)
            return true
        }
        if let id = info.draggingPasteboard.string(forType: Self.location) {
            guard item as? Section === locations, index >= 0 else { return false }
            Settings.arrangeLocations(Order.move(id, before: locations.places.indices.contains(index) ? locations.places[index].info.id : nil, in: locations.places.map(\.info.id)))
            return true
        }
        if item as? Section === favorites, index >= 0 {
            let urls = arriving(info).urls
            Settings.insertFavorites(urls, before: favorites.places.indices.contains(index) ? favorites.places[index].info.url : nil)
            return !urls.isEmpty
        }
        guard let place = item as? Place else { return false }
        if place.info.kind == .airDrop {
            let files = info.draggingPasteboard.files
            // Let the drag end first. AirDrop opens a window of its own.
            Task { onAirDrop?(files) }
            return !files.isEmpty
        }
        if place.info.kind == .trash {
            let files = info.draggingPasteboard.files
            if Self.toTrash(info) != .delete { Task { await FileChanges.shared.delete(files, window: self.view.window) } }
            return !files.isEmpty
        }
        let operation = dropRules.operation(for: info, into: place.info.url), urls = info.draggingPasteboard.files
        guard !operation.isEmpty else { return false }
        Task { _ = await FileChanges.shared.transfer(urls, to: place.info.url, move: operation == .move, window: view.window) }
        return true
    }

    // MARK: Outline

    func outlineView(_ view: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? Section)?.places.count ?? (item as? Place)?.branches?.count ?? (item == nil ? sections.count : 0)
    }

    func outlineView(_ view: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? Section)?.places[index] ?? (item as? Place)?.branches?[index] ?? sections[index]
    }

    func outlineView(_ view: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let place = item as? Place else { return item is Section }
        return isTree && place.info.isPlace && place.branches?.isEmpty != true
    }
    func outlineView(_ view: NSOutlineView, isGroupItem item: Any) -> Bool { item is Section }
    func outlineView(_ view: NSOutlineView, shouldSelectItem item: Any) -> Bool { item is Place }
    func outlineView(_ view: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat { item is Section || (item as? Place)?.parent != nil ? 26 : (item as? Place).flatMap { spaces[$0.info.url] } == nil ? 32 : 40 }

    func outlineView(_ view: NSOutlineView, tintConfigurationForItem item: Any) -> NSTintConfiguration? {
        guard let place = item as? Place else { return nil }
        return locations.places.contains(place.root) ? .monochrome : .init(fixedColor: .systemBlue)
    }

    func outlineView(_ view: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        let place = item as? Place
        let id = NSUserInterfaceItemIdentifier(place == nil ? "section" : "place")
        let cell = view.makeView(withIdentifier: id, owner: nil) as? PlaceCell ?? makeCell(id, withIcon: place != nil)
        if let place {
            cell.textField?.stringValue = place.info.title
            cell.imageView?.image = (place.info.symbol == Self.applications ? Self.applicationsIcon : nil)
                ?? Glyph.image(place.info.symbol)
                ?? NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            var isConnected = true
            if case .cloudDrive(_, let connected) = place.info.kind { isConnected = connected }
            // A drive that is not connected steps back.
            cell.imageView?.alphaValue = isConnected ? 1 : 0.5
            cell.textField?.alphaValue = isConnected ? 1 : 0.6
            cell.eject.isHidden = place.info.isConnecting || !place.info.canEject && !(isConnected && place.info.isCloudDrive)
            if place.info.isConnecting { cell.spinner.startAnimation(nil) } else { cell.spinner.stopAnimation(nil) }
            cell.end?.constant = cell.eject.isHidden && !place.info.isConnecting ? -4 : -20
            cell.show(spaces[place.info.url])
            cell.toolTip = nil
            if place.info.kind == .recent { cell.toolTip = (place.info.url.path as NSString).abbreviatingWithTildeInPath }
        } else {
            cell.textField?.stringValue = (item as? Section)?.part.title ?? ""
            cell.add.isHidden = item as? Section === recents || item as? Section === searches
            cell.add.toolTip = text(item as? Section === favorites ? "Add Folder…" : "Add a Location")
            cell.add.setAccessibilityLabel(cell.add.toolTip)
            cell.tree.isHidden = item as? Section !== favorites
            cell.tree.contentTintColor = isTree ? .controlAccentColor : .secondaryLabelColor
            cell.tree.setAccessibilityValue(isTree)
        }
        return cell
    }

    /// Finder's own symbol, which is not among the public ones. The grid stands in if a later macOS moves it.
    private nonisolated static let applications = "square.grid.3x3"
    private static let applicationsIcon: NSImage? = {
        // The largest version, scaled down. Apple's own 18-pixel version is garbled.
        guard let file = NSImage(contentsOfFile: "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/SidebarApplicationsFolder.icns"),
              let largest = file.representations.max(by: { $0.pixelsWide < $1.pixelsWide }) else { return nil }
        let icon = NSImage(size: NSSize(width: 18, height: 18))
        largest.size = icon.size
        icon.addRepresentation(largest)
        icon.isTemplate = true
        return icon
    }()

    private func makeCell(_ id: NSUserInterfaceItemIdentifier, withIcon: Bool) -> PlaceCell {
        let cell = PlaceCell()
        cell.identifier = id
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cell.addSubview(label)
        cell.textField = label
        var leading = label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2)
        if withIcon {
            label.font = .systemFont(ofSize: 13, weight: .medium)
            let icon = NSImageView()
            icon.symbolConfiguration = .init(pointSize: 15, weight: .regular)
            icon.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(icon)
            cell.imageView = icon
            leading = label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 30)
            cell.bar.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(cell.bar)
            NSLayoutConstraint.activate([
                icon.centerXAnchor.constraint(equalTo: cell.leadingAnchor, constant: 13),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                cell.bar.leadingAnchor.constraint(equalTo: label.leadingAnchor, constant: 2), cell.bar.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -24),
                cell.bar.heightAnchor.constraint(equalToConstant: 3), cell.bar.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 4),
            ])
        }
        if withIcon {
            let eject = cell.eject
            eject.image = NSImage(systemSymbolName: "eject.fill", accessibilityDescription: text("Eject"))
            eject.target = self
            eject.action = #selector(ejectPressed(_:))
            eject.isBordered = false
            eject.symbolConfiguration = .init(pointSize: 10, weight: .regular)
            eject.contentTintColor = .secondaryLabelColor
            eject.toolTip = text("Eject")
            eject.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(eject)
            cell.spinner.style = .spinning
            cell.spinner.controlSize = .small
            cell.spinner.isDisplayedWhenStopped = false
            cell.spinner.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(cell.spinner)
            NSLayoutConstraint.activate([
                eject.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2), eject.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                cell.spinner.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2), cell.spinner.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        } else {
            let add = cell.add
            add.image = NSImage(systemSymbolName: "plus", accessibilityDescription: text("Add a Location"))
            add.symbolConfiguration = .init(pointSize: 10, weight: .bold)
            add.contentTintColor = .secondaryLabelColor
            add.isBordered = false
            add.toolTip = text("Add a Location")
            add.target = self
            add.action = #selector(showAddMenu(_:))
            add.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(add)
            let tree = cell.tree
            tree.image = NSImage(systemSymbolName: "list.bullet.indent", accessibilityDescription: text("Folder Tree"))
            tree.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
            tree.isBordered = false
            tree.toolTip = text("Folder Tree")
            tree.target = self
            tree.action = #selector(treePressed(_:))
            tree.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(tree)
            NSLayoutConstraint.activate([
                tree.leadingAnchor.constraint(equalTo: add.trailingAnchor, constant: 2), tree.centerYAnchor.constraint(equalTo: add.centerYAnchor),
                tree.widthAnchor.constraint(equalToConstant: 20), tree.heightAnchor.constraint(equalToConstant: 20),
                add.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 2), add.centerYAnchor.constraint(equalTo: label.centerYAnchor),
                add.widthAnchor.constraint(equalToConstant: 20), add.heightAnchor.constraint(equalToConstant: 20),
            ])
        }
        let middle = label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        cell.middle = middle
        let end = label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4)
        cell.end = end
        NSLayoutConstraint.activate([
            leading,
            end,
            middle,
        ])
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isMarking else { return }
        let event = NSApp.currentEvent
        let isCommandClick = event?.modifierFlags.contains(.command) == true && [.leftMouseDown, .leftMouseUp].contains(event?.type)
        // Command-click on the current place takes its highlight away instead of selecting it.
        let row = outline.selectedRow >= 0 ? outline.selectedRow : isCommandClick ? outline.clickedRow : -1
        let place = outline.item(atRow: row) as? Place
        if let place, !isCommandClick, place.info.leadsSomewhere { choose(place); return }
        // Going past with the arrow keys does nothing yet. Return does.
        if place != nil, event?.type == .keyDown { return }
        Task {
            if let current { markCurrent(current) }
            guard let place else { return }
            if place.info.isPlace { onOpenInTab?(place.info.url) } else { choose(place) }
        }
    }
}

extension SidebarViewController.PlaceInfo {
    /// Something with files to show right now.
    nonisolated var isPlace: Bool {
        switch kind {
        case .folder, .own, .recent: true
        case .cloudDrive(_, let isConnected): isConnected
        case .airDrop, .network, .photos, .drives, .trash, .search: false
        }
    }

    nonisolated var isCloudDrive: Bool { if case .cloudDrive = kind { true } else { false } }
    /// Clicking it changes what the window shows, so it stays highlighted.
    nonisolated var leadsSomewhere: Bool { isPlace || [.photos, .drives, .trash].contains(kind) || isSearch }
    nonisolated var isSearch: Bool { if case .search = kind { true } else { false } }
}

/// One row of the sidebar.
final class PlaceCell: NSTableCellView {
    let bar = DiskBar(), eject = NSButton(), spinner = NSProgressIndicator(), add = NSButton(), tree = NSButton()
    var middle: NSLayoutConstraint?, end: NSLayoutConstraint?

    /// With a bar below it, the name moves up a little.
    func show(_ space: DiskSpace?) {
        bar.space = space
        middle?.constant = space == nil ? 0 : -4
        toolTip = space?.summary
    }
}

/// The sidebar is narrow. A bar that lies on top leaves the names their room, even where scroll bars are always shown.
private final class SlimScrollView: NSScrollView {
    override var scrollerStyle: NSScroller.Style { get { .overlay } set { super.scrollerStyle = .overlay } }
}
