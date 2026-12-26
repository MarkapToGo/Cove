import Foundation

/// Finds items by name in a folder and everything below it. Blocking: call it off the main thread.
public enum FolderSearch {
    /// Hands over results in small groups. Stops at the limit, or when cancelled. Apps are not searched inside.
    public static func find(
        in folder: URL, includeHidden: Bool, limit: Int = 2000, cancellation: FileOperations.Cancellation,
        matches: @Sendable (String, URL) -> Bool, found: @Sendable ([FileItem]) -> Void
    ) {
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !includeHidden { options.insert(.skipsHiddenFiles) }
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: options) else { return }
        var batch: [FileItem] = [], count = 0, kinds: [String: String] = [:]
        var last = ContinuousClock.now
        func flush() {
            if !batch.isEmpty { found(batch) }
            batch = []
            last = .now
        }
        while !cancellation.isCancelled, count < limit, let url = walk.nextObject() as? URL {
            // Listing a folder that is only in the cloud would download its contents.
            if url.hasDirectoryPath, FolderSize.isOnlyInCloud(url) { walk.skipDescendants() }
            if matches(url.lastPathComponent.replacing(":", with: "/"), url), let item = DirectoryReader.item(url, &kinds) {
                batch.append(item)
                count += 1
            }
            if batch.count >= 100 || (!batch.isEmpty && last.duration(to: .now) > .milliseconds(200)) { flush() }
        }
        if !cancellation.isCancelled { flush() }
    }
}
