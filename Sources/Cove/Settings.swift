import AppKit
import CoveCore
import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    nonisolated static let settingsChanged = Notification.Name("CoveSettingsChanged")
}

/// Everything Cove remembers about how it should behave.
enum Settings {
    static let hiddenFiles = "ShowHiddenFiles", foldersOnTop = "FoldersOnTop", startFolder = "StartFolder"
    static let folderSizes = "ShowFolderSizes", history = "KeepHistory"
    static let terminalButton = "TerminalButton"
    static let finderClicks = "FinderClicksOpenCove"
    static let menuIcons = "ShowMenuIcons", shelf = "ShowShelf"
    nonisolated static let diskSpace = "ShowDiskSpace", airDrop = "ShowAirDrop", network = "ShowNetwork", photos = "ShowPhotos", driveIcons = "ShowDriveIcons"
    /// A double-click opens such files in Cove, and not in their app.
    nonisolated static let textEditor = "TextEditor", markdown = "MarkdownEditor", tables = "TableEditor", trees = "TreeEditor", databases = "DatabaseViewer", fonts = "FontViewer", startsReading = "StartsReading", lineNumbers = "LineNumbers"
    static let folderTree = "FolderTree"
    /// Off until the user wants it: reading files takes longer than reading names.
    static let searchesInside = "SearchInsideFiles"
    static let compare = "Compare"
    nonisolated static let drives = "ShowDrives", trash = "ShowTrash"
    /// Off until the user wants it. It makes the sidebar busier.
    static var showsTree: Bool { UserDefaults.standard.bool(forKey: folderTree) }
    static let cutting = "CutFiles", appearance = "Appearance"
    /// Off, ⌘X does nothing with files, as in Finder.
    static var cutsFiles: Bool { shows(cutting) }

    /// Dark until the user chooses something else.
    enum Look: String, CaseIterable {
        case dark, light, system
        var title: String {
            switch self {
            case .dark: text("Dark")
            case .light: text("Light")
            case .system: text("Like the Mac")
            }
        }
    }

    static func applyLook() {
        let look = UserDefaults.standard.string(forKey: appearance).flatMap(Look.init) ?? .dark
        NSApp.appearance = look == .system ? nil : NSAppearance(named: look == .dark ? .darkAqua : .aqua)
    }

    /// Off until the user allows it.
    nonisolated static let cloudInBackground = "CloudInBackground"
    nonisolated static var runsCloudInBackground: Bool { UserDefaults.standard.bool(forKey: cloudInBackground) }
    private nonisolated static let sidebar = "SidebarFolders", arranged = "Favorites"

    private nonisolated static let driveChoices = "DriveIconChoices"

    /// The icon the user chose for a drive, if any. Kept per drive, so it is there again the next time.
    nonisolated static func driveChoice(_ id: String) -> String? {
        UserDefaults.standard.dictionary(forKey: driveChoices)?[id] as? String
    }

    /// Nil goes back to what Cove finds out by itself.
    nonisolated static func setDriveChoice(_ symbol: String?, for id: String) {
        var choices = UserDefaults.standard.dictionary(forKey: driveChoices) ?? [:]
        choices[id] = symbol
        UserDefaults.standard.set(choices, forKey: driveChoices)
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }

    /// For everything that is on until it is switched off.
    nonisolated static func shows(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    enum Start: String, CaseIterable {
        case home, last, desktop, documents, downloads

        var title: String {
            switch self {
            case .home: text("Home Folder")
            case .last: text("Last Folder Used")
            case .desktop: text("Desktop")
            case .documents: text("Documents")
            case .downloads: text("Downloads")
            }
        }
    }

    static var keepsFoldersOnTop: Bool { UserDefaults.standard.object(forKey: foldersOnTop) as? Bool ?? true }

    static var showsFolderSizes: Bool { UserDefaults.standard.object(forKey: folderSizes) as? Bool ?? true }
    static var keepsHistory: Bool { UserDefaults.standard.object(forKey: history) as? Bool ?? true }

    nonisolated static let standardFavorites: [URL] = [
        URL(filePath: "/Applications", directoryHint: .isDirectory),
        .desktopDirectory, .documentsDirectory, .downloadsDirectory, .picturesDirectory, .musicDirectory, .moviesDirectory,
    ]

    /// The favorites in the sidebar, in the user's order.
    nonisolated static var favorites: [URL] {
        get {
            // Until something is changed: the usual ones, then folders added with an older version.
            UserDefaults.standard.stringArray(forKey: arranged).map(folders) ?? standardFavorites + folders(UserDefaults.standard.stringArray(forKey: sidebar) ?? [])
        }
        set {
            var seen = Set<String>()
            UserDefaults.standard.set(newValue.map(\.path).filter { seen.insert($0).inserted }, forKey: arranged)
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
        }
    }

    nonisolated private static func folders(_ paths: [String]) -> [URL] { paths.map { URL(filePath: $0, directoryHint: .isDirectory) } }

    /// Adds folders or moves them to another place. Without a next one they go to the end.
    nonisolated static func insertFavorites(_ urls: [URL], before next: URL?) {
        let moving = Set(urls.map(\.path)), old = favorites
        // The next one may be moving itself. Then the one after it counts.
        let next = next.flatMap { next in old.firstIndex { $0.path == next.path } }.flatMap { old[$0...].first { !moving.contains($0.path) } }
        var new = old.filter { !moving.contains($0.path) }
        new.insert(contentsOf: urls, at: next.flatMap { next in new.firstIndex { $0.path == next.path } } ?? new.count)
        favorites = new
    }

    /// The usual ones in their usual order, then everything else.
    nonisolated static func restoreFavorites() { favorites = standardFavorites + favorites }

    // MARK: Archives

    /// What a double-click on an archive does.
    enum ArchiveAction: String, CaseIterable {
        case unpack, unpackAndTrash, look, app
        var title: String {
            switch self {
            case .unpack: text("Unpacks it")
            case .unpackAndTrash: text("Unpacks it and moves the archive to the Trash")
            case .look: text("Shows what is inside")
            case .app: text("Opens it in another app")
            }
        }
    }

    static let archives = "ArchiveAction", archiveAppPath = "ArchiveApp"
    /// Like Finder until the user chooses something else.
    static var archiveAction: ArchiveAction { UserDefaults.standard.string(forKey: archives).flatMap(ArchiveAction.init) ?? .unpack }
    /// Nil means the one macOS uses.
    static var archiveApp: URL? {
        guard let path = UserDefaults.standard.string(forKey: archiveAppPath), !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    /// Apps on this Mac that open Zip files.
    static func appsForArchives() -> [URL] {
        var seen = Set<String>()
        return NSWorkspace.shared.urlsForApplications(toOpen: .zip).filter { $0 != Bundle.main.bundleURL && seen.insert($0.lastPathComponent).inserted }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    // MARK: The order of the sidebar

    /// The sections of the sidebar.
    nonisolated enum Part: String, CaseIterable, Sendable {
        case favorites, searches, recents, locations
        @MainActor var title: String {
            switch self {
            case .favorites: text("Favorites")
            case .searches: text("Searches")
            case .recents: text("Recent")
            case .locations: text("Locations")
            }
        }
    }

    /// Searches that were kept, in the order of the sidebar.
    nonisolated static var searches: [SavedSearch] {
        get { UserDefaults.standard.data(forKey: "Searches").flatMap { try? JSONDecoder().decode([SavedSearch].self, from: $0) } ?? [] }
        set { if let data = try? JSONEncoder().encode(newValue) { save(data, forKey: "Searches") } }
    }

    nonisolated static let recents = "ShowRecents"
    nonisolated private static let partOrder = "SidebarOrder", locationOrder = "LocationOrder", hiddenLocations = "HiddenLocations"
    /// Off until the user wants it.
    nonisolated static var showsRecents: Bool { UserDefaults.standard.bool(forKey: recents) }

    nonisolated static var parts: [Part] {
        get { Order.merge(UserDefaults.standard.stringArray(forKey: partOrder) ?? [], with: Part.allCases.map(\.rawValue)).compactMap(Part.init) }
        set { save(newValue.map(\.rawValue), forKey: partOrder) }
    }

    /// Every location Cove knows, in the user's order. New ones stand where they usually do.
    nonisolated static func arranged(_ places: [SidebarViewController.PlaceInfo]) -> [SidebarViewController.PlaceInfo] {
        let order = Order.merge(UserDefaults.standard.stringArray(forKey: locationOrder) ?? [], with: places.map(\.id))
        let positions = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return places.sorted { positions[$0.id, default: 0] < positions[$1.id, default: 0] }
    }

    /// Disks that are not plugged in right now keep their place.
    nonisolated static func arrangeLocations(_ ids: [String]) {
        save(Order.merge(ids, with: UserDefaults.standard.stringArray(forKey: locationOrder) ?? []), forKey: locationOrder)
    }

    /// These had a switch of their own before the others.
    nonisolated private static let switches = ["cove:airdrop": airDrop, "cove:photos": photos, "cove:drives": drives, "cove:network": network, "cove:trash": trash]

    nonisolated static func showsLocation(_ id: String) -> Bool {
        if let key = switches[id] { return shows(key) }
        return UserDefaults.standard.stringArray(forKey: hiddenLocations)?.contains(id) != true
    }

    nonisolated static func showLocation(_ id: String, _ isShown: Bool) {
        if let key = switches[id] { save(isShown, forKey: key); return }
        let others = (UserDefaults.standard.stringArray(forKey: hiddenLocations) ?? []).filter { $0 != id }
        save(isShown ? others : others + [id], forKey: hiddenLocations)
    }

    nonisolated private static func save(_ value: Any, forKey key: String) {
        UserDefaults.standard.set(value, forKey: key)
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }

    static var newWindowFolder: URL {
        switch UserDefaults.standard.string(forKey: startFolder).flatMap(Start.init) ?? .home {
        case .home: .homeDirectory
        case .last: RecentFolders.all.first { FileManager.default.fileExists(atPath: $0.path) } ?? .homeDirectory
        case .desktop: .desktopDirectory
        case .documents: .documentsDirectory
        case .downloads: .downloadsDirectory
        }
    }

    static func openPrivacy(fullDiskAccess: Bool) {
        let page = fullDiskAccess ? "Privacy_AllFiles" : "Privacy_FilesAndFolders"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page)") { NSWorkspace.shared.open(url) }
    }

    /// macOS has no question for this. Being able to open one of its protected files is the sign.
    static var hasFullDiskAccess: Bool {
        let file = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        guard file >= 0 else { return false }
        close(file)
        return true
    }
}

/// The parts of the settings that can change outside the window.
final class SettingsState: ObservableObject {
    @Published var hasAccess = Settings.hasFullDiskAccess
    @Published var hasRecents = !RecentFolders.all.isEmpty
    @Published var folders = Settings.favorites
    @Published var parts = Settings.parts
    @Published var archiveApps = Settings.appsForArchives()
    @Published var locations: [SidebarViewController.PlaceInfo] = []
    @Published var shown: Set<String> = []
    @Published var kinds = NewFile.all { didSet { NewFile.all = kinds } }
    @Published var kindsShown = NewFile.shown { didSet { NewFile.shown = kindsShown } }
    @Published var newEnding = ""

    /// The kind being typed, if it isn't there yet.
    var newKind: NewFile? { NewFile.own(newEnding).flatMap { kinds.contains($0) ? nil : $0 } }
    func addKind() {
        guard let kind = newKind else { return NSSound.beep() }
        kinds.append(kind)
        kindsShown.insert(kind.ending)
        newEnding = ""
    }
    func remove(_ kind: NewFile) {
        kinds.removeAll { $0 == kind }
        kindsShown.remove(kind.ending)
    }
    @Published var hasViews = !FolderViews.isEmpty

    func addFolders() {
        guard let window = NSApp.keyWindow else { return }
        Task {
            Settings.favorites += await FolderChooser.choose(title: text("Add Folder"), button: text("Add"), allowsSeveral: true, over: window)
            refresh()
        }
    }

    func remove(_ folder: URL) {
        Settings.favorites.removeAll { $0 == folder }
        refresh()
    }

    func refresh() {
        hasAccess = Settings.hasFullDiskAccess
        refreshSidebar()
        hasRecents = !RecentFolders.all.isEmpty
        hasViews = !FolderViews.isEmpty
    }

    func refreshSidebar() {
        folders = Settings.favorites
        parts = Settings.parts
        Task {
            let connecting = CloudDrives.shared.connecting
            locations = await Background.run { SidebarViewController.locations(connecting: connecting) }
            shown = Set(locations.map(\.id).filter(Settings.showsLocation))
        }
    }
}

/// A short list whose rows can be dragged up and down.
private struct SortableList<Item, Row: View>: View {
    let items: [Item]
    let id: KeyPath<Item, String>
    let onMove: ([Item]) -> Void
    @ViewBuilder let row: (Item) -> Row
    private static var height: CGFloat { 26 }

    var body: some View {
        List {
            ForEach(items, id: id) { item in
                HStack(spacing: 8) {
                    row(item)
                    Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
                }
                .lineLimit(1)
                .frame(height: Self.height)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .contentShape(Rectangle())
                .contextMenu {
                    // Also for those who can't drag.
                    Button(text("Move Up")) { step(item, -1) }.disabled(position(item) == 0)
                    Button(text("Move Down")) { step(item, 1) }.disabled(position(item) == items.count - 1)
                }
            }
            .onMove { from, to in
                var new = items
                new.move(fromOffsets: from, toOffset: to)
                onMove(new)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDisabled(true)
        .environment(\.defaultMinListRowHeight, Self.height)
        .frame(height: CGFloat(items.count) * Self.height)
    }

    private func position(_ item: Item) -> Int? { items.firstIndex { $0[keyPath: id] == item[keyPath: id] } }

    private func step(_ item: Item, _ by: Int) {
        guard let index = position(item), items.indices.contains(index + by) else { return }
        var new = items
        new.swapAt(index, index + by)
        onMove(new)
    }
}

struct SettingsView: View {
    @AppStorage(Settings.startFolder) private var start = Settings.Start.home.rawValue
    @AppStorage(Settings.foldersOnTop) private var foldersOnTop = true
    @AppStorage(Settings.hiddenFiles) private var hiddenFiles = false
    @AppStorage(Settings.folderSizes) private var folderSizes = true
    @AppStorage(Settings.searchesInside) private var searchesInside = false
    @AppStorage(Settings.compare) private var compare = true
    @AppStorage(Settings.history) private var history = true
    @AppStorage(Settings.menuIcons) private var menuIcons = true
    @AppStorage(Settings.terminalButton) private var terminalButton = false
    @AppStorage(Settings.finderClicks) private var finderClicks = false
    @AppStorage(Settings.textEditor) private var textEditor = true
    @AppStorage(Settings.markdown) private var markdown = true
    @AppStorage(Settings.tables) private var tables = true
    @AppStorage(Settings.trees) private var trees = true
    @AppStorage(Settings.databases) private var databases = true
    @AppStorage(Settings.fonts) private var fonts = true
    @AppStorage(Settings.startsReading) private var startsReading = false
    @AppStorage(Settings.lineNumbers) private var lineNumbers = true
    @AppStorage(Settings.cutting) private var cutting = true
    @AppStorage(Settings.appearance) private var look = Settings.Look.dark.rawValue
    @AppStorage(FolderViews.setting) private var remembersViews = true
    @AppStorage(FolderViews.standardMode) private var standardMode = ViewMode.list.rawValue
    @AppStorage(Settings.archives) private var archives = Settings.ArchiveAction.unpack.rawValue
    @AppStorage(Settings.archiveAppPath) private var archiveApp = ""
    @AppStorage(CodeInk.setting) private var colorsCode = true
    @AppStorage(Settings.folderTree) private var folderTree = false
    @AppStorage(Settings.recents) private var recents = false
    @AppStorage(Settings.shelf) private var shelf = true
    @AppStorage(Settings.diskSpace) private var diskSpace = true
    @AppStorage(Settings.driveIcons) private var driveIcons = true
    @AppStorage(Settings.cloudInBackground) private var cloudInBackground = false
    @StateObject private var download = RcloneInstaller()
    @StateObject private var state = SettingsState()
    @ObservedObject private var updater = Updater.shared
    @AppStorage(Updater.setting) private var updatesItself = true

    var body: some View {
        Form {
            Section(text("Updates")) {
                Toggle(isOn: $updatesItself) {
                    Text(text("Keep Cove up to date"))
                    Text(text("Looks on GitHub once a day. A new version is loaded in the background and is there the next time you open Cove."))
                }
                .disabled(updater.obstacle != nil)
                LabeledContent {
                    if case .ready = updater.state { Button(text("Restart Now")) { updater.restart(nil) } }
                    else if updater.isBusy { ProgressView().controlSize(.small) }
                    else { Button(text("Check Now")) { Task { await updater.check() } }.disabled(updater.obstacle != nil) }
                } label: {
                    Text(verbatim: "Cove \(Updater.version)")
                    Text(updater.summary)
                }
            }
            Section {
                Picker(text("New windows show"), selection: $start) {
                    ForEach(Settings.Start.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                Picker(text("Appearance"), selection: $look) {
                    ForEach(Settings.Look.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                Toggle(text("Keep folders on top when sorting by name"), isOn: $foldersOnTop)
                Toggle(text("Show Hidden Files"), isOn: $hiddenFiles)
                Toggle(text("Show folder sizes in the list"), isOn: $folderSizes)
                Toggle(isOn: $searchesInside) {
                    Text(text("Also search inside files"))
                    Text(text("Finds files with the words written in them. The bar above the results has the same switch."))
                }
                Toggle(isOn: $compare) {
                    Text(text("Compare folders and files"))
                    Text(text("With two panes, a button at the top shows what is new, missing or different. Two chosen files can be compared with a right-click."))
                }
                Toggle(text("Show icons in right-click menus"), isOn: $menuIcons)
                Toggle(isOn: $terminalButton) {
                    Text(text("Terminal button beside the path"))
                    Text(text("Opens the folder on screen in Terminal with one click."))
                }
                Toggle(isOn: $finderClicks) {
                    HStack(spacing: 8) { Text(text("A click on Finder in the Dock opens Cove")); BetaMark() }
                    Text(text("Works while Cove is running. The click also hides the open Finder windows."))
                }
                Toggle(isOn: $cutting) {
                    Text(text("Cut files with ⌘X"))
                    Text(text("Cut files turn pale and move when you paste them. Without this, ⌘X only works in texts, as in Finder."))
                }
                Toggle(isOn: $history) {
                    Text(text("Keep a history"))
                    Text(text("Lists what you moved, renamed and deleted since Cove was opened, each with its own undo."))
                }
            }
            Section(text("View")) {
                Toggle(isOn: $remembersViews) {
                    Text(text("Each folder remembers its view"))
                    Text(text("Icons, list or columns, icon size and order. Folders inside follow until you choose something else there."))
                }
                if remembersViews {
                    Picker(text("All other folders open as"), selection: $standardMode) {
                        ForEach(ViewMode.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                    }
                    LabeledContent(text("Remembered views")) {
                        Button(text("Forget All")) { FolderViews.forget(); state.refresh() }.disabled(!state.hasViews)
                    }
                }
            }
            Section {
                Toggle(text("Open text files in Cove"), isOn: $textEditor)
                Toggle(text("Open Markdown in Cove"), isOn: $markdown)
                Toggle(text("Open CSV tables in Cove"), isOn: $tables)
                Toggle(isOn: $trees) {
                    Text(text("Settings files also as a tree"))
                    Text(text("JSON, JSON5, SNBT, TOML, INI, plist, and .config, .cfg, .conf and .properties files."))
                }
                Toggle(text("Open SQLite databases in Cove"), isOn: $databases)
                Toggle(text("Open fonts in Cove"), isOn: $fonts)
                Toggle(isOn: $startsReading) {
                    Text(text("Start with the table, tree or preview"))
                    Text(text("Switched off, every file opens as text to edit. The buttons at the top change the view."))
                }
                Toggle(text("Colors for code"), isOn: $colorsCode)
                Toggle(text("Line numbers for code"), isOn: $lineNumbers)
            } header: {
                Text(text("Files Cove Opens Itself"))
            } footer: {
                Text(text("Switched off, a double-click opens them in their usual app. “Open With” always offers both.")).foregroundStyle(.secondary)
            }
            Section {
                SortableList(items: state.kinds, id: \.ending) { state.kinds = $0 } row: { kind in
                    Image(nsImage: kind.icon).resizable().frame(width: 18, height: 18)
                    Text(kind.title)
                    Text(verbatim: "." + kind.ending).foregroundStyle(.secondary)
                    Spacer()
                    if kind.isOwn {
                        Button { state.remove(kind) } label: { Image(systemName: "minus.circle").foregroundStyle(.secondary) }
                            .buttonStyle(.plain)
                            .help(text("Remove"))
                            .accessibilityLabel(text("Remove"))
                    }
                    Toggle(kind.title, isOn: Binding { state.kindsShown.contains(kind.ending) } set: { isShown in
                        if isShown { state.kindsShown.insert(kind.ending) } else { state.kindsShown.remove(kind.ending) }
                    }).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
                HStack {
                    Text(text("Add a file type"))
                    Spacer()
                    TextField(text("Add a file type"), text: $state.newEnding, prompt: Text(verbatim: ".json").foregroundStyle(.tertiary))
                        .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 110)
                        .onSubmit { state.addKind() }
                    Button(text("Add")) { state.addKind() }.disabled(state.newKind == nil)
                }
            } header: {
                Text(text("New File"))
            } footer: {
                Text(text("What a right-click offers under “New File”. Drag to change the order.")).foregroundStyle(.secondary)
            }
            Section {
                Picker(text("A double-click"), selection: $archives) {
                    ForEach(Settings.ArchiveAction.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                if archives == Settings.ArchiveAction.app.rawValue {
                    Picker(text("App"), selection: $archiveApp) {
                        Text(text("Default App")).tag("")
                        ForEach(state.archiveApps, id: \.path) { Text(FileManager.default.displayName(atPath: $0.path)).tag($0.path) }
                    }
                }
            } header: {
                Text(text("Archives such as Zip and tar"))
            } footer: {
                Text(text("Right-click an archive to unpack it or look inside, whatever is chosen here.")).foregroundStyle(.secondary)
            }
            Section {
                AppIconPicker()
            } header: {
                Text(text("App icon"))
            } footer: {
                Text(text("Shown while Cove is open. When it is closed, the Dock shows the first one.")).foregroundStyle(.secondary)
            }
            Section(text("Sidebar")) {
                Toggle(isOn: $folderTree) {
                    Text(text("Folder Tree"))
                    Text(text("Unfolds folders right in the sidebar. The button beside “Favorites” switches it too."))
                }
                Toggle(isOn: $diskSpace) {
                    Text(text("How full each disk is"))
                    Text(text("A thin bar under its name. It turns red when a disk is almost full."))
                }
                Toggle(isOn: $driveIcons) {
                    Text(text("Different icons for each type of drive"))
                    Text(text("NVMe drives, SSDs, hard disks, USB sticks and memory cards each look different."))
                }
                Toggle(text("Shelf"), isOn: $shelf)
                Toggle(isOn: $recents) {
                    Text(text("Recent"))
                    Text(text("The folders you use most and the ones opened last. What is already in the sidebar is left out."))
                }
            }
            Section {
                SortableList(items: state.parts, id: \.rawValue) { state.parts = $0; Settings.parts = $0 } row: { part in
                    Text(part.title)
                    Spacer()
                    if part == .recents, !recents { Text(text("Off")).foregroundStyle(.secondary) }
                }
            } header: {
                Text(text("Order of the sidebar"))
            } footer: {
                Text(text("Drag to change the order, here or right in the sidebar.")).foregroundStyle(.secondary)
            }
            Section {
                SortableList(items: state.folders, id: \.path) { state.folders = $0; Settings.favorites = $0 } row: { folder in
                    Image(systemName: "folder").foregroundStyle(.blue).frame(width: 20)
                    Text(FileManager.default.displayName(atPath: folder.path))
                    Spacer()
                    Button { state.remove(folder) } label: { Image(systemName: "minus.circle").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .help(text("Remove"))
                        .accessibilityLabel(text("Remove"))
                }
                HStack {
                    Button(text("Add Folder…")) { state.addFolders() }
                    Button(text("Restore Default Favorites")) { Settings.restoreFavorites(); state.refresh() }
                }
            } header: {
                Text(text("Favorites"))
            }
            Section {
                SortableList(items: state.locations, id: \.id) { state.locations = $0; Settings.arrangeLocations($0.map(\.id)) } row: { place in
                    Image(nsImage: Glyph.image(place.symbol) ?? NSImage()).renderingMode(.template).foregroundStyle(.secondary).frame(width: 20)
                    Text(place.title)
                    Spacer()
                    Toggle(place.title, isOn: Binding { state.shown.contains(place.id) } set: { isShown in
                        if isShown { state.shown.insert(place.id) } else { state.shown.remove(place.id) }
                        Settings.showLocation(place.id, isShown)
                    })
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                }
            } header: {
                Text(text("Locations"))
            } footer: {
                Text(text("Switched off, a place is only hidden. Nothing is disconnected or deleted.")).foregroundStyle(.secondary)
            }
            Section {
                Toggle(isOn: $cloudInBackground) {
                    Text(text("Keep cloud drives connected in the background"))
                    Text(text("rclone connects them when Cove opens and keeps running after you quit. Otherwise they are disconnected when you quit."))
                }
                LabeledContent {
                    if let progress = download.progress { ProgressView(value: progress).frame(width: 120) }
                    else if download.tool == nil { Button(text("Download")) { download.start() } }
                    else { Label(text("Installed"), systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                } label: {
                    Text(verbatim: "rclone")
                    Text(download.problem ?? download.tool.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? text("The free tool that connects cloud drives. %@ from rclone.org.", RcloneInstaller.size))
                }
            } header: {
                HStack(spacing: 8) { Text(text("Cloud drives")); BetaMark() }
            }
            Section {
                LabeledContent {
                    if state.hasAccess {
                        Label(text("Allowed"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button(text("Open System Settings")) { Settings.openPrivacy(fullDiskAccess: true) }
                    }
                } label: {
                    Text(text("Full Disk Access"))
                    Text(text("Optional. With it, macOS stops asking about each folder, and folder sizes are complete."))
                }
                LabeledContent {
                    Button(text("Clear")) { RecentFolders.clear(); state.refresh() }.disabled(!state.hasRecents)
                } label: {
                    Text(text("Recent folders"))
                    Text(text("Quick jump and the sidebar suggest them. The list stays on this Mac."))
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 600)
        .onChange(of: foldersOnTop) { NotificationCenter.default.post(name: .settingsChanged, object: nil) }
        .onChange(of: hiddenFiles) { NotificationCenter.default.post(name: .settingsChanged, object: nil) }
        .onChange(of: folderSizes) { NotificationCenter.default.post(name: .settingsChanged, object: nil) }
        .onChange(of: history) { NotificationCenter.default.post(name: .settingsChanged, object: nil) }
        .onChange(of: [searchesInside, compare, shelf, diskSpace, driveIcons, recents, folderTree, terminalButton]) { NotificationCenter.default.post(name: .settingsChanged, object: nil) }
        .onChange(of: [remembersViews, colorsCode, lineNumbers]) { NotificationCenter.default.post(name: .settingsChanged, object: nil) }
        .onChange(of: standardMode) { NotificationCenter.default.post(name: .settingsChanged, object: nil) }
        .onChange(of: look) { Settings.applyLook() }
        .onChange(of: finderClicks) { FinderClicks.shared.update() }
        .onAppear { state.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in state.refresh() }
        // Something was dragged in the sidebar.
        .onReceive(NotificationCenter.default.publisher(for: .settingsChanged)) { _ in state.refreshSidebar() }
    }
}
