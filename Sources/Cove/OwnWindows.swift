import AppKit
import CoveCore

/// The files Cove opens in windows of its own. Each kind can be switched off.
enum OwnWindows {
    nonisolated enum Kind { case text, database, font }

    /// What a file could be shown as, whatever the settings say. Blocking.
    nonisolated static func kind(of url: URL) -> Kind? {
        if FontWindows.isFont(url) { return .font }
        if Database.isDatabase(url) { return .database }
        if TextFile.isText(url) || TreeText.isTree(url) && isSmall(url) { return .text }
        return nil
    }

    /// Whether a double-click opens this file here. Blocking.
    nonisolated static func wants(_ url: URL) -> Bool {
        if FontWindows.isFont(url) { return Settings.shows(Settings.fonts) }
        if Settings.shows(Settings.databases), Database.isDatabase(url) { return true }
        if TreeText.isTree(url), Settings.shows(Settings.trees) { return isSmall(url) }
        if TableText.isTable(url) { return Settings.shows(Settings.tables) && TextFile.isText(url) }
        if TextFile.isMarkdown(url) { return Settings.shows(Settings.markdown) && TextFile.isText(url) }
        return Settings.shows(Settings.textEditor) && TextFile.opensAsText(url)
    }

    nonisolated private static func isSmall(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]) else { return false }
        return values.isRegularFile == true && (values.fileSize ?? 0) <= TextFile.largest
    }

    /// Shows a file, or brings its window back. False if it is not what it seems.
    static func show(_ url: URL, beside window: NSWindow?) async -> Bool {
        switch await Background.run({ kind(of: url) }) {
        case .text: await TextEditors.shared.show(url, beside: window)
        case .database: await DatabaseWindows.shared.show(url, beside: window)
        case .font: await FontWindows.shared.show(url, beside: window)
        case nil: false
        }
    }
}
