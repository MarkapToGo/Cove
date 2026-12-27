import AppKit
import CoveCore

/// The cloud drives in the sidebar. A click connects one, and it stays connected until it is disconnected.
final class CloudDrives {
    static let shared = CloudDrives()
    nonisolated static let changed = Notification.Name("CoveCloudDrivesChanged")

    nonisolated struct Drive: Sendable, Equatable {
        let name: String
        let isEncrypted: Bool
        /// Which service it is on, in rclone's words. Drives connected by older versions don't know.
        var service = ""
    }

    /// Another folder and settings file, for tests.
    nonisolated static let place = ProcessInfo.processInfo.environment["COVE_DRIVES"].map { URL(filePath: $0, directoryHint: .isDirectory) } ?? Rclone.standardDrives
    nonisolated private static let prefix = place.path(percentEncoded: false)
    /// Tests use an rclone with settings of its own.
    nonisolated(unsafe) static var tested: Rclone?
    nonisolated static var rclone: Rclone? { tested ?? Rclone.find().map { Rclone(tool: $0, drives: place) } }

    /// Files here come over the internet, so nothing is read from them unasked.
    nonisolated static func holds(_ url: URL) -> Bool { url.path.hasPrefix(prefix) }

    /// A drive is the top. The folders above it are Cove's own business.
    nonisolated static func isTop(_ url: URL) -> Bool { holds(url) && url.standardizedFileURL.deletingLastPathComponent().path == place.standardizedFileURL.path }

    /// The drive a folder is on, if that drive is not connected now.
    static func missingDrive(for url: URL) -> String? {
        guard holds(url), let rclone, let name = url.path.dropFirst(prefix.count).split(separator: "/").first.map(String.init) else { return nil }
        return rclone.isConnected(name) ? nil : name
    }

    private(set) var connecting: Set<String> = [] { didSet { NotificationCenter.default.post(name: Self.changed, object: nil) } }

    /// Cove is about to quit.
    private var isEnding = false

    private nonisolated static let key = "CloudDrives"
    nonisolated static var saved: [Drive] {
        get { (UserDefaults.standard.array(forKey: key) as? [[String: String]] ?? []).compactMap { entry in entry["name"].map { Drive(name: $0, isEncrypted: entry["type"] == "crypt", service: entry["service"] ?? "") } } }
        set {
            UserDefaults.standard.set(newValue.map { ["name": $0.name, "type": $0.isEncrypted ? "crypt" : "", "service": $0.service] }, forKey: key)
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    func add(_ drive: Drive) { if !Self.saved.contains(where: { $0.name == drive.name }) { Self.saved.append(drive) } }

    /// The folder of the drive, connected if needed. Nil if that didn't work, which the user is told.
    /// Quietly means that nobody is waiting for it, so a problem is not worth a window. The drive then stays pale.
    @discardableResult func connect(_ name: String, window: NSWindow?, quietly: Bool = false) async -> URL? {
        guard !connecting.contains(name) else { return nil }
        guard let rclone = Self.rclone else {
            if quietly { return nil }
            await show(text("Cloud drives need rclone."), text("It is no longer installed on this Mac."), window)
            return nil
        }
        connecting.insert(name)
        let result = await Background.run { Result { try rclone.connect(name) } }
        connecting.remove(name)
        switch result {
        case .success(let folder): return folder
        case .failure(let error):
            if quietly || isEnding { return nil }
            await show(text("“%@” could not be connected.", name), error.localizedDescription, window)
            return nil
        }
    }

    /// When Cove opens, if the user allowed it.
    func connectAll() {
        guard Settings.runsCloudInBackground, Self.rclone != nil else { return }
        for drive in Self.saved { Task { await connect(drive.name, window: nil, quietly: true) } }
    }

    /// When Cove quits, unless the user allowed the drives to go on. Waits a few seconds at most.
    /// If files are still being uploaded then, the drives stay connected so that rclone can finish. So does a drive in use.
    func disconnectAll() async {
        guard !Settings.runsCloudInBackground, let rclone = Self.rclone else { return }
        isEnding = true
        defer { isEnding = false }
        // One that is just being connected would otherwise be there after Cove is gone.
        let late = connecting
        for _ in 0..<200 where !connecting.isDisjoint(with: late) { try? await Task.sleep(for: .milliseconds(50)) }
        let names = late.union(Self.saved.map(\.name)).filter(rclone.isConnected)
        guard !names.isEmpty else { return }
        var isDone = false
        Task { await Background.run {
                let end = Date.now.addingTimeInterval(6)
                while rclone.isUploading { if Date.now > end { return }; usleep(200_000) }
                for name in names { try? rclone.disconnect(name) }
            }
            isDone = true
        }
        for _ in 0..<200 where !isDone { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// Also while one is still being connected.
    var hasConnected: Bool {
        guard let rclone = Self.rclone else { return false }
        return !connecting.isEmpty || Self.saved.contains { rclone.isConnected($0.name) }
    }

    /// Takes a drive out of the sidebar. One that is still connected would go on where nobody sees it, so it is disconnected first.
    func remove(_ name: String, window: NSWindow?) async {
        while connecting.contains(name) { try? await Task.sleep(for: .milliseconds(100)) }
        if let rclone = Self.rclone, rclone.isConnected(name), await !disconnect(name, window: window) { return }
        Self.saved.removeAll { $0.name == name }
    }

    /// False if it stays connected.
    @discardableResult func disconnect(_ name: String, window: NSWindow?) async -> Bool {
        guard let rclone = Self.rclone, await FileChanges.shared.confirm(
            text("Disconnect “%@”?", name), text("Your files stay in the cloud. Changes that are still being uploaded continue the next time you connect it."),
            yes: text("Disconnect"), no: text("Cancel"), window: window
        ) else { return false }
        let problem = await Background.run { () -> String? in
            do { try rclone.disconnect(name); return nil } catch { return error.localizedDescription }
        }
        if let problem { await show(text("“%@” could not be disconnected.", name), problem, window) }
        NotificationCenter.default.post(name: Self.changed, object: nil)
        return problem == nil
    }

    private func show(_ title: String, _ details: String, _ window: NSWindow?) async {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = details
        if let window, window.attachedSheet == nil { await alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}
