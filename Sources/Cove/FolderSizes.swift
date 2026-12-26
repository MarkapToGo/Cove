import AppKit
import CoveCore

/// Measures folders for the list in the background and remembers the results for a while.
final class FolderSizes {
    static let shared = FolderSizes()

    private struct Known { let bytes: Int64; let date: Date }
    private var known: [String: Known] = [:]
    private var waiting: [URL] = []
    private var measuring: Set<String> = []
    private var listeners: [String: [(Int64) -> Void]] = [:]
    private var hasFullAccess = Settings.hasFullDiskAccess

    private init() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(checkAccess), name: NSApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(filesChanged), name: FileChanges.didFinish, object: nil)
    }

    @objc private func checkAccess() { hasFullAccess = Settings.hasFullDiskAccess }
    /// Old values stay visible until the new ones are there.
    @objc private func filesChanged() { known = known.mapValues { Known(bytes: $0.bytes, date: .distantPast) } }

    var measured: [String: Int64] { known.mapValues(\.bytes) }

    /// Returns what is known now, and calls back when a fresh value arrives.
    func size(of item: FileItem, ready: @escaping (Int64) -> Void) -> Int64? {
        guard Settings.showsFolderSizes, item.size == nil, !item.isSymbolicLink, mayMeasure(item.url) else { return nil }
        let path = item.url.path, old = known[path]
        if let old, old.date.timeIntervalSinceNow > -60 { return old.bytes }
        listeners[path, default: []].append(ready)
        if !measuring.contains(path) {
            waiting.removeAll { $0.path == path }
            waiting.append(item.url)
            next()
        }
        return old?.bytes
    }

    /// Three at a time. What came on screen last goes first.
    private func next() {
        while measuring.count < 3, let url = waiting.popLast() {
            let path = url.path, skip = !hasFullAccess
            measuring.insert(path)
            Task {
                let size = await Background.run { FolderSize.measure(url, skippingLibraries: skip, cancellation: .init()) }
                measuring.remove(path)
                let ready = listeners.removeValue(forKey: path) ?? []
                if let size {
                    known[path] = Known(bytes: size.bytes, date: .now)
                    for call in ready { call(size.bytes) }
                }
                next()
            }
        }
    }

    // MARK: Privacy

    private static let openedKey = "OpenedFolders"
    private static let askedAbout: Set<String> = Set([URL.desktopDirectory, .documentsDirectory, .downloadsDirectory, .picturesDirectory, .musicDirectory, .moviesDirectory].map(\.path))

    /// macOS asks before an app looks into these. Showing the home folder must not set off a row of questions,
    /// so they are measured only once the user has opened them in Cove, or allowed Full Disk Access.
    func wasOpened(_ url: URL) {
        let path = url.path
        guard Self.askedAbout.contains(path) else { return }
        let opened = UserDefaults.standard.stringArray(forKey: Self.openedKey) ?? []
        if !opened.contains(path) { UserDefaults.standard.set(opened + [path], forKey: Self.openedKey) }
    }

    func mayMeasure(_ url: URL) -> Bool {
        if CloudDrives.holds(url) { return false }
        let path = url.path, home = NSHomeDirectory()
        if path.hasPrefix("/Volumes/"), url.deletingLastPathComponent().path == "/Volumes" { return false }
        if hasFullAccess { return true }
        if path == "/" || home == path || home.hasPrefix(path + "/") { return false }
        if path == home + "/Library" || path.hasPrefix(home + "/Library/") { return false }
        return !Self.askedAbout.contains(path) || UserDefaults.standard.stringArray(forKey: Self.openedKey)?.contains(path) == true
    }
}
