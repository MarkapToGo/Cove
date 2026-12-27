import AppKit
import SwiftUI

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var browsers: [BrowserWindowController] = []
    private let settings = NSHostingSceneRepresentation { SwiftUI.Settings { SettingsView() } }

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        Adoption.run()
        Settings.applyLook()
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.addSceneRepresentation(settings)
        NSApp.mainMenu = MainMenu.make()
        if AppIcon.chosen != .standard { AppIcon.apply() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if browsers.isEmpty { openWindow(at: Settings.newWindowFolder) }
        NSApp.activate()
        CloudDrives.shared.connectAll()
        Updater.shared.start()
        FinderClicks.shared.update()
    }

    func applicationWillTerminate(_ notification: Notification) { Updater.shared.finish() }

    @objc func checkForUpdates(_ sender: Any?) {
        showSettings(sender)
        Task { await Updater.shared.check() }
    }

    /// Folders dropped on the Dock icon, or opened with Cove from elsewhere.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.hasDirectoryPath { openWindow(at: url) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { openWindow(at: Settings.newWindowFolder) }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// Stopping in the middle of a copy is safe, but only when the user wants it.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        TextEditors.shared.finishTyping()
        if TextEditors.shared.open.contains(where: \.hasChanges) {
            // Asked again once everything is saved, for what else may still be running.
            Task { if await TextEditors.shared.closeAll() { NSApp.terminate(nil) } else { Updater.shared.stayed() } }
            return .terminateCancel
        }
        guard !FileChanges.shared.activities.isEmpty else {
            guard !Settings.runsCloudInBackground, CloudDrives.shared.hasConnected else { return .terminateNow }
            Task { await CloudDrives.shared.disconnectAll(); NSApp.reply(toApplicationShouldTerminate: true) }
            return .terminateLater
        }
        Task {
            let quit = await FileChanges.shared.confirm(
                text("Cove is still working on your files."), text("Quitting stops it. Finished items stay where they are."),
                yes: text("Stop and Quit"), no: text("Continue"), window: nil
            )
            guard quit else { TextEditors.shared.stayed(); Updater.shared.stayed(); NSApp.reply(toApplicationShouldTerminate: false); return }
            for activity in FileChanges.shared.activities { activity.cancellation.cancel() }
            while !FileChanges.shared.activities.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
            await CloudDrives.shared.disconnectAll()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    @objc func showSettings(_ sender: Any?) { settings.environment.openSettings() }

    @objc func newWindow(_ sender: Any?) {
        openWindow(at: browsers.first { $0.window?.isKeyWindow == true }?.folder ?? Settings.newWindowFolder)
    }

    @objc func newTab(_ sender: Any?) {
        if let front = browsers.first(where: { $0.window?.isKeyWindow == true }) {
            openTabs(at: [front.folder], next: front)
        } else {
            openWindow(at: Settings.newWindowFolder)
        }
    }

    /// Opens tabs to the right of the given one and shows the last.
    private func openTabs(at urls: [URL], next browser: BrowserWindowController) {
        var last = browser
        for url in urls {
            let tab = makeBrowser(at: url, like: browser)
            if let window = tab.window { last.window?.addTabbedWindow(window, ordered: .above) }
            last = tab
        }
        last.window?.makeKeyAndOrderFront(nil)
    }

    private func makeBrowser(at url: URL, like other: BrowserWindowController? = nil) -> BrowserWindowController {
        let browser = BrowserWindowController(folder: url, viewMode: other?.viewMode)
        browser.onClose = { [weak self] closed in self?.browsers.removeAll { $0 === closed } }
        browser.onOpenInTabs = { [weak self, weak browser] urls in
            if let browser { self?.openTabs(at: urls, next: browser) }
        }
        browsers.append(browser)
        return browser
    }

    private func openWindow(at url: URL) {
        let previous = browsers.last
        let browser = makeBrowser(at: url)
        if let front = previous?.window, let window = browser.window {
            window.setFrame(front.frame, display: false)
            window.cascadeTopLeft(from: NSPoint(x: front.frame.minX + 24, y: front.frame.maxY - 24))
        }
        browser.showWindow(nil)
    }
}
