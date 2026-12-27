import Foundation

/// Finds items in a folder and everything below it, by name, by what is written in them and by rules. Blocking: call it off the main thread.
public enum FolderSearch {
    public struct Found: Sendable {
        public let item: FileItem
        /// Where the words are in the file, if they were looked for there.
        public let lines: [TextSearch.Hit], count: Int
    }

    /// Hands over results in small groups. Stops at the limit, or when cancelled. Apps are not searched inside.
    /// With "inside", files also count if the words are written in them. "mayRead" leaves some out of that.
    public static func find(
        in folder: URL, isDeep: Bool = true, includeHidden: Bool, limit: Int = 2000, rules: SearchRules = SearchRules(), inside: TextSearch? = nil, mayRead: @Sendable (URL) -> Bool = { _ in true }, cancellation: FileOperations.Cancellation,
        matches: @Sendable (String, URL) -> Bool, found: @Sendable ([Found]) -> Void
    ) {
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !includeHidden { options.insert(.skipsHiddenFiles) }
        if !isDeep { options.insert(.skipsSubdirectoryDescendants) }
        // Inside a linked folder, files are named by their real place, as in the list.
        let own = DirectoryReader.behindLink(folder), system = DirectoryReader.systemCounterpart(of: folder)
        // Those still to be read inside wait here with the others, so all keep their order.
        var batch: [(url: URL, isNamed: Bool)] = [], count = 0, kinds: [String: String] = [:]
        var last = ContinuousClock.now
        func flush() {
            defer { batch = []; last = .now }
            // What doesn't fit anyway need not be read.
            if !rules.isEmpty {
                batch = batch.filter { one in DirectoryReader.item(one.url, &kinds).map { rules.fits($0) } ?? false }
            }
            guard !batch.isEmpty else { return }
            var read = [(lines: [TextSearch.Hit], count: Int)](repeating: ([], 0), count: batch.count)
            if let inside {
                let urls = batch.map(\.url)
                read.withUnsafeMutableBufferPointer { places in
                    nonisolated(unsafe) let places = places
                    DispatchQueue.concurrentPerform(iterations: urls.count) { if !cancellation.isCancelled, mayRead(urls[$0]) { places[$0] = inside.hits(in: urls[$0]) } }
                }
            }
            var result: [Found] = []
            for (one, hits) in zip(batch, read) where (one.isNamed || hits.count > 0) && count < limit {
                guard let item = DirectoryReader.item(one.url, &kinds) else { continue }
                result.append(Found(item: item, lines: hits.lines, count: hits.count))
                count += 1
            }
            if !result.isEmpty, !cancellation.isCancelled { found(result) }
        }
        for start in [own, system].compactMap(\.self) {
            guard let walk = FileManager.default.enumerator(at: start, includingPropertiesForKeys: [.isDirectoryKey], options: options) else { continue }
            while !cancellation.isCancelled, count < limit, let url = walk.nextObject() as? URL {
                // Apple's own apps are looked through too, as in the list. What is in both places is found once.
                if start == system, FileOperations.exists(own.appending(path: url.pathComponents.suffix(walk.level).joined(separator: "/"))) { continue }
                // Listing a folder that is only in the cloud would download its contents.
                let isAway = url.hasDirectoryPath && FolderSize.isOnlyInCloud(url)
                if isAway { walk.skipDescendants() }
                // The list shows "Bilder" for "Pictures", so both names count.
                let isNamed = matches(url.lastPathComponent.replacing(":", with: "/"), url) || url.hasDirectoryPath && !isAway && DirectoryReader.translatedName(of: url).map { matches($0, url) } == true
                if isNamed || inside != nil && !url.hasDirectoryPath && mayRead(url) { batch.append((url, isNamed)) }
                if batch.count >= 100 || (!batch.isEmpty && last.duration(to: .now) > .milliseconds(200)) { flush() }
            }
        }
        if !cancellation.isCancelled { flush() }
    }
}
