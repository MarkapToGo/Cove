import Foundation

/// Adds up everything inside a folder. Blocking: call it off the main thread.
public struct FolderSize: Sendable, Equatable {
    public var bytes: Int64 = 0
    /// Folders that could not be read, so the real size may be larger.
    public var unreadable = 0
    public init(bytes: Int64 = 0, unreadable: Int = 0) { self.bytes = bytes; self.unreadable = unreadable }

    /// Folders that are only in the cloud. Listing one would download its contents.
    static func isOnlyInCloud(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path(percentEncoded: false), &info) == 0 && info.st_flags & UInt32(SF_DATALESS) != 0
    }

    /// Skipping libraries leaves out photo and music libraries, which macOS asks about separately.
    /// Stays on the same disk, does not follow links, and counts files with several names once, unless each name should count. Nil if cancelled.
    public static func measure(_ url: URL, skippingLibraries: Bool = false, countingEachName: Bool = false, cancellation: FileOperations.Cancellation) -> FolderSize? {
        var result = FolderSize()
        var seen = Set<UInt64>()
        guard let path = strdup(url.path(percentEncoded: false)) else { return result }
        defer { free(path) }
        var paths: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let walk = fts_open(&paths, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else {
            result.unreadable = 1
            return result
        }
        defer { fts_close(walk) }
        while let entry = fts_read(walk) {
            if cancellation.isCancelled { return nil }
            switch Int32(entry.pointee.fts_info) {
            case FTS_D:
                let isInCloud = (entry.pointee.fts_statp?.pointee.st_flags ?? 0) & UInt32(SF_DATALESS) != 0
                let name = String(cString: entry.pointee.fts_path)
                if isInCloud || skippingLibraries && (name.hasSuffix(".photoslibrary") || name.hasSuffix(".musiclibrary") || name.hasSuffix(".tvlibrary")) {
                    fts_set(walk, entry, FTS_SKIP)
                    if !isInCloud { result.unreadable += 1 }
                }
            case FTS_F:
                guard let info = entry.pointee.fts_statp?.pointee else { continue }
                if !countingEachName, info.st_nlink > 1, !seen.insert(UInt64(info.st_ino)).inserted { continue }
                result.bytes += Int64(info.st_size)
            case FTS_DNR, FTS_ERR, FTS_NS: result.unreadable += 1
            default: break
            }
        }
        return result
    }
}
