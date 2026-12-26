import AppKit

/// Opens Cove when Finder is clicked in the Dock. macOS keeps Finder there and has no setting for this,
/// so Cove notices the click, hides Finder and takes its place.
final class FinderClicks {
    static let shared = FinderClicks()

    private var monitor: Any?
    private var pressed: TimeInterval?
    private var work: Task<Void, Never>?

    /// Follows the setting. While it is off, nothing is watched.
    func update() {
        let isOn = UserDefaults.standard.bool(forKey: Settings.finderClicks)
        if isOn, monitor == nil {
            monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
                MainActor.assumeIsolated { self?.noticed(event) }
            }
        } else if !isOn, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
            pressed = nil
            work?.cancel()
        }
    }

    /// Only a short, plain click that starts and ends on Finder counts. Drags, menus and long presses stay with the Dock.
    private func noticed(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            let isPlain = event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
            pressed = isPlain && Self.isOnFinder(NSEvent.mouseLocation) ? event.timestamp : nil
        } else if let start = pressed {
            pressed = nil
            if event.timestamp - start < 0.5, Self.isOnFinder(NSEvent.mouseLocation) { takeOver() }
        }
    }

    /// Cove comes forward at once. Finder shows itself a moment later, and again if it makes a new window, so it is hidden each time.
    private func takeOver() {
        work?.cancel()
        work = Task {
            guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return }
            comeForward()
            let end = ContinuousClock.now + .milliseconds(900)
            while ContinuousClock.now < end {
                if finder.isActive || !finder.isHidden { finder.hide() }
                try? await Task.sleep(for: .milliseconds(8))
                if Task.isCancelled { return }
            }
            if !NSApp.isActive { comeForward() }
        }
    }

    /// Opening itself again is what a click on Cove in the Dock does: it comes to the front, with a new window if it has none.
    private func comeForward() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
    }

    private static func isOnFinder(_ point: NSPoint) -> Bool {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first,
              let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }),
              let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return false }
        // The Dock also draws other things, such as Mission Control. Those are on other levels.
        let level = Int(CGWindowLevelForKey(.dockWindow))
        let numbers = Set(windows.filter { $0[kCGWindowOwnerPID as String] as? pid_t == dock.processIdentifier && $0[kCGWindowLayer as String] as? Int == level }
            .compactMap { $0[kCGWindowNumber as String] as? Int })
        guard !numbers.isEmpty else { return false }
        let side = DockSide(rawValue: UserDefaults(suiteName: "com.apple.dock")?.string(forKey: "orientation") ?? "") ?? .bottom
        return side.isFirstIcon(at: point, on: screen.frame) { numbers.contains(NSWindow.windowNumber(at: $0, belowWindowWithWindowNumber: 0)) }
    }
}

/// Where the Dock is. Finder is always its first icon: on the left, or at the top when the Dock stands upright.
enum DockSide: String {
    case bottom, left, right

    /// The first icon is as long as the Dock is thick, less the margin that the Dock has on both sides of it.
    func isFirstIcon(at point: NSPoint, on screen: NSRect, isDock: (NSPoint) -> Bool) -> Bool {
        guard isDock(point) else { return false }
        /// How far the Dock goes on from the point in one direction.
        func reach(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
            var steps: CGFloat = 0
            while steps < 4000 {
                let next = NSPoint(x: point.x + x * (steps + 2), y: point.y + y * (steps + 2))
                guard screen.contains(next), isDock(next) else { break }
                steps += 2
            }
            return steps
        }
        let (before, thickness) = self == .bottom ? (reach(-1, 0), reach(0, 1) + reach(0, -1)) : (reach(0, 1), reach(1, 0) + reach(-1, 0))
        // A Dock as thick as this is no Dock: then its shape is not known, and Finder keeps the click.
        guard thickness < min(screen.width, screen.height) / 3 else { return false }
        return before < thickness * 0.92
    }
}
