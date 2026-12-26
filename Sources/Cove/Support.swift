import AppKit
import CoveCore
import UniformTypeIdentifiers

/// Looks up a text in the Mac's language. The key is the English text.
func text(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: key, table: nil)
}

func text(_ key: String, _ values: any CVarArg...) -> String {
    String(format: text(key), locale: .current, arguments: values)
}

enum Background {
    /// Runs blocking disk work without holding up the window.
    nonisolated static func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }
}

/// Shows a type icon at once, then the file's own icon when it has been read.
final class IconStore {
    static let shared = IconStore()

    private struct Loaded: @unchecked Sendable { let image: NSImage? }
    private let icons = NSCache<NSURL, NSImage>()
    private var generic: [String: NSImage] = [:]

    private init() { icons.countLimit = 4000 }

    func icon(for item: FileItem, ready: @escaping (NSImage) -> Void) -> NSImage {
        if let icon = icons.object(forKey: item.url as NSURL) { return icon }
        let url = item.url
        // Looking for an icon of its own would fetch parts of the file.
        if CloudDrives.holds(url) { return placeholder(for: item) }
        Task {
            let loaded = await Background.run {
                Loaded(image: (try? url.resourceValues(forKeys: [.effectiveIconKey]))?.effectiveIcon as? NSImage)
            }
            guard let image = loaded.image else { return }
            icons.setObject(image, forKey: url as NSURL)
            ready(image)
        }
        return placeholder(for: item)
    }

    private func placeholder(for item: FileItem) -> NSImage {
        let key = item.isFolder ? "/" : item.url.pathExtension.lowercased()
        if let icon = generic[key] { return icon }
        let type: UTType = item.isFolder ? .folder : UTType(filenameExtension: key) ?? .data
        let icon = NSWorkspace.shared.icon(for: type)
        generic[key] = icon
        return icon
    }
}
