import CoreServices
import Foundation

/// Reports which folders at or below a root have changed. Stops when released.
public final class FolderWatcher: @unchecked Sendable {
    public struct Change: Sendable {
        /// Folders whose contents changed, without a trailing slash.
        public var folders: Set<String> = []
        /// The system lost track of details: everything on screen should be read again.
        public var everything = false
        /// The watched folder itself was moved, renamed or deleted.
        public var rootMoved = false
    }

    private final class Handler: Sendable {
        let call: @Sendable (Change) -> Void
        init(_ call: @escaping @Sendable (Change) -> Void) { self.call = call }
    }

    private var stream: FSEventStreamRef?

    /// `onChange` is called on a background queue.
    public init?(_ root: URL, latency: TimeInterval = 0.25, onChange: @escaping @Sendable (Change) -> Void) {
        // The stream retains the handler, so a late event can never reach a freed object.
        let handler = Handler(onChange)
        var context = FSEventStreamContext()
        context.info = Unmanaged.passUnretained(handler).toOpaque()
        context.retain = { info in
            guard let info else { return nil }
            _ = Unmanaged<Handler>.fromOpaque(info).retain()
            return info
        }
        context.release = { info in
            guard let info else { return }
            Unmanaged<Handler>.fromOpaque(info).release()
        }

        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let names = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            var change = Change()
            for index in 0..<min(count, names.count) {
                let flag = Int(flags[index])
                if flag & kFSEventStreamEventFlagRootChanged != 0 { change.rootMoved = true }
                if flag & kFSEventStreamEventFlagMustScanSubDirs != 0 { change.everything = true }
                var path = names[index]
                while path.count > 1, path.hasSuffix("/") { path.removeLast() }
                change.folders.insert(path)
            }
            Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue().call(change)
        }

        let created = withExtendedLifetime(handler) {
            FSEventStreamCreate(
                nil, callback, &context,
                [DirectoryReader.canonicalPath(root)] as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                latency,
                FSEventStreamCreateFlags(
                    kFSEventStreamCreateFlagUseCFTypes
                        | kFSEventStreamCreateFlagNoDefer
                        | kFSEventStreamCreateFlagWatchRoot
                )
            )
        }
        guard let created else { return nil }
        stream = created
        FSEventStreamSetDispatchQueue(created, DispatchQueue(label: "cove.watcher", qos: .utility))
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            stream = nil
            return nil
        }
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
