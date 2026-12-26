import AppKit

/// How full a disk is.
nonisolated struct DiskSpace: Sendable, Equatable {
    let used: Int64, total: Int64
    var share: Double { min(1, max(0, Double(used) / Double(total))) }

    /// Nil if the disk doesn't say. Some cloud drives report a made-up size of a million gigabytes.
    static func of(_ url: URL) -> DiskSpace? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? url.resourceValues(forKeys: keys), let total = values.volumeTotalCapacity.map(Int64.init), total > 0, total < 1 << 50 else { return nil }
        // Finder's number, which counts space that macOS frees when needed. Only Apple's own disk format has it.
        let important = values.volumeAvailableCapacityForImportantUsage ?? 0
        let free = important > 0 ? important : Int64(values.volumeAvailableCapacity ?? 0)
        return DiskSpace(used: max(0, total - free), total: total)
    }

    @MainActor var summary: String {
        let format = ByteCountFormatter()
        format.countStyle = .file
        return text("%@ free of %@", format.string(fromByteCount: total - used), format.string(fromByteCount: total))
    }
}

/// The thin bar under a disk's name.
final class DiskBar: NSView {
    var space: DiskSpace? {
        didSet {
            isHidden = space == nil
            needsDisplay = true
        }
    }

    override func draw(_ dirty: NSRect) {
        guard let space else { return }
        let radius = bounds.height / 2
        NSColor.tertiaryLabelColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        (space.share > 0.9 ? NSColor.systemRed : .secondaryLabelColor).setFill()
        let filled = NSRect(x: 0, y: 0, width: max(bounds.height, bounds.width * space.share), height: bounds.height)
        NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius).fill()
    }
}
