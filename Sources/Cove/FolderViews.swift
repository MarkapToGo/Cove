import AppKit
import CoveCore

/// How each folder was last shown: its view, icon size and order. Folders inside it follow, until they get a view of their own.
enum FolderViews {
    struct Look: Equatable {
        var mode: ViewMode, iconSide: Double, key: ListOrder.Key, isAscending: Bool
    }

    static let setting = "RememberFolderViews", changed = "FolderViews", standardMode = "ViewMode"
    /// Everything stays quick with this many. The ones not used for longest go first.
    private static let most = 1000
    static var isOn: Bool { Settings.shows(setting) }
    static var isEmpty: Bool { UserDefaults.standard.dictionary(forKey: changed)?.isEmpty ?? true }

    static func remember(_ look: Look, for folder: URL) {
        var all = UserDefaults.standard.dictionary(forKey: changed) ?? [:]
        all[folder.standardizedFileURL.path] = ["mode": look.mode.rawValue, "icons": look.iconSide, "order": look.key.rawValue, "ascending": look.isAscending, "date": Date()] as [String: Any]
        if all.count > most {
            func date(_ entry: Any) -> Date { (entry as? [String: Any])?["date"] as? Date ?? .distantPast }
            for (path, _) in all.sorted(by: { date($0.value) < date($1.value) }).prefix(all.count - most) { all[path] = nil }
        }
        UserDefaults.standard.set(all, forKey: changed)
    }

    /// Its own, or the one of the closest folder around it. Nil if there is none.
    static func look(of folder: URL) -> Look? {
        guard let all = UserDefaults.standard.dictionary(forKey: changed), !all.isEmpty else { return nil }
        var folder = folder.standardizedFileURL
        if let own = read(all[folder.path]) { return own }
        while folder.path != "/" {
            folder.deleteLastPathComponent()
            // The home folder and whole disks speak only for themselves. Otherwise one click there would change everything.
            if isTop(folder) { return nil }
            if let found = read(all[folder.path]) { return found }
        }
        return nil
    }

    static func forget() {
        UserDefaults.standard.removeObject(forKey: changed)
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }

    private static func isTop(_ folder: URL) -> Bool {
        let parts = folder.pathComponents
        return folder.path == URL.homeDirectory.path || parts.count <= 2 || parts.count == 3 && parts[1] == "Volumes" || CloudDrives.isTop(folder)
    }

    private static func read(_ entry: Any?) -> Look? {
        guard let entry = entry as? [String: Any], let mode = (entry["mode"] as? String).flatMap(ViewMode.init),
              let key = (entry["order"] as? String).flatMap(ListOrder.Key.init) else { return nil }
        return Look(mode: mode, iconSide: entry["icons"] as? Double ?? 64, key: key, isAscending: entry["ascending"] as? Bool ?? true)
    }
}
