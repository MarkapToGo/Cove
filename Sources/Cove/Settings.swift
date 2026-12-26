import AppKit
import SwiftUI

extension Notification.Name {
    nonisolated static let settingsChanged = Notification.Name("CoveSettingsChanged")
}

/// Everything Cove remembers about how it should behave.
enum Settings {
    static let hiddenFiles = "ShowHiddenFiles", foldersOnTop = "FoldersOnTop", startFolder = "StartFolder"
    static let folderSizes = "ShowFolderSizes", history = "KeepHistory"
    static let menuIcons = "ShowMenuIcons", shelf = "ShowShelf"
    nonisolated static let diskSpace = "ShowDiskSpace", airDrop = "ShowAirDrop", network = "ShowNetwork", photos = "ShowPhotos", driveIcons = "ShowDriveIcons"
    /// A double-click opens such files in Cove, and not in their app.
    static let textEditor = "TextEditor", markdown = "MarkdownEditor"
    static let folderTree = "FolderTree"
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
private final class SettingsState: ObservableObject {
    @Published var hasAccess = Settings.hasFullDiskAccess
    @Published var hasRecents = !RecentFolders.all.isEmpty
    @Published var folders = Settings.favorites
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
        folders = Settings.favorites
        hasRecents = !RecentFolders.all.isEmpty
        hasViews = !FolderViews.isEmpty
    }
}

struct SettingsView: View {
    @AppStorage(Settings.startFolder) private var start = Settings.Start.home.rawValue
    @AppStorage(Settings.foldersOnTop) private var foldersOnTop = true
    @AppStorage(Settings.hiddenFiles) private var hiddenFiles = false
    @AppStorage(Settings.folderSizes) private var folderSizes = true
    @AppStorage(Settings.history) private var history = true
    @AppStorage(Settings.menuIcons) private var menuIcons = true
    @AppStorage(Settings.textEditor) private var textEditor = true
    @AppStorage(Settings.markdown) private var markdown = true
    @AppStorage(Settings.cutting) private var cutting = true
    @AppStorage(Settings.appearance) private var look = Settings.Look.dark.rawValue
    @AppStorage(FolderViews.setting) private var remembersViews = true
    @AppStorage(FolderViews.standardMode) private var standardMode = ViewMode.list.rawValue
    @AppStorage(CodeInk.setting) private var colorsCode = true
    @AppStorage(Settings.folderTree) private var folderTree = false
    @AppStorage(Settings.drives) private var drives = true
    @AppStorage(Settings.trash) private var trash = true
    @AppStorage(Settings.shelf) private var shelf = true
    @AppStorage(Settings.diskSpace) private var diskSpace = true
    @AppStorage(Settings.airDrop) private var airDrop = true
    @AppStorage(Settings.network) private var network = true
    @AppStorage(Settings.photos) private var photos = true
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
                Toggle(text("Show icons in right-click menus"), isOn: $menuIcons)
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
                Toggle(text("Colors for code"), isOn: $colorsCode)
            } header: {
                Text(text("Text and Markdown"))
            } footer: {
                Text(text("Switched off, a double-click opens them in their usual app. “Open With” always offers both.")).foregroundStyle(.secondary)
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
                Toggle(text("Photos"), isOn: $photos)
                Toggle(text("AirDrop"), isOn: $airDrop)
                Toggle(text("Network"), isOn: $network)
                Toggle(text("Drives"), isOn: $drives)
                Toggle(text("Trash"), isOn: $trash)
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
            Section(text("Favorites")) {
                ForEach(state.folders, id: \.path) { folder in
                    LabeledContent {
                        Button(text("Remove")) { state.remove(folder) }
                    } label: {
                        Label(FileManager.default.displayName(atPath: folder.path), systemImage: "folder")
                        Text((folder.path as NSString).abbreviatingWithTildeInPath)
                    }
                }
                HStack {
                    Button(text("Add Folder…")) { state.addFolders() }
                    Button(text("Restore Default Favorites")) { Settings.restoreFavorites(); state.refresh() }
                }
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
                    Text(text("Quick jump suggests them. The list stays on this Mac."))
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 600)
        .onChange(of: foldersOnTop) { NotificationCenter.default.post(name: .settingsChanged, object: nil) }
        .onChange(of: hiddenFiles) { NotificationCenter.default.post(name: .settingsChanged, object: nil) }
        .onChange(of: folderSizes) { NotificationCenter.default.post(name: .settingsChanged, object: nil) }
        .onChange(of: history) { NotificationCenter.default.post(name: .settingsChanged, object: nil) }
        .onChange(of: [shelf, diskSpace, airDrop, network, photos, driveIcons, drives, trash, folderTree]) { NotificationCenter.default.post(name: .settingsChanged, object: nil) }
        .onChange(of: [remembersViews, colorsCode]) { NotificationCenter.default.post(name: .settingsChanged, object: nil) }
        .onChange(of: standardMode) { NotificationCenter.default.post(name: .settingsChanged, object: nil) }
        .onChange(of: look) { Settings.applyLook() }
        .onAppear { state.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in state.refresh() }
    }
}
