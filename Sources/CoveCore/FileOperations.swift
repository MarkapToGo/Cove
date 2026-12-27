import AppKit
import Synchronization

/// Every change Cove makes to files goes through here. Blocking: call it off the main thread.
///
/// Three rules hold throughout:
/// - Nothing is ever overwritten. Placing a file fails if the name is taken.
/// - Whatever has to go, goes to the Trash. Only cloud drives, which have none, allow deleting for good, through `deleteForGood`.
/// - Every change is recorded as steps that can be reversed.
public struct FileOperations: Sendable {
    /// One change that was made, with enough detail to reverse it.
    public enum Step: Sendable, Equatable {
        case created(URL)
        case moved(from: URL, to: URL)
        case trashed(original: URL, trash: URL)
        /// Tags, permissions or the lock, not the content.
        case changed(URL, from: Attribute, to: Attribute)
    }

    public enum Attribute: Sendable, Equatable {
        case tags([Tag])
        case mode(UInt16)
        case locked(Bool)
    }

    public enum Choice: Sendable { case keepBoth, replace, skip }

    public enum Problem: Error, Equatable {
        case intoItself
        case wouldReplaceItsOwnFolder
        case originalKept
        case nameTaken
        case nameEmpty
        case nameTooLong
        case nameNotAllowed
        case notOnCloudDrive
        case archiveUnreadable
        case changedMeanwhile
    }

    public struct Failure: Sendable {
        public let url: URL
        public let error: any Error
    }

    public struct Outcome: Sendable {
        public var steps: [Step] = []
        /// Where the affected items are now.
        public var results: [URL] = []
        public var failures: [Failure] = []
        public var wasCancelled = false
        public init() {}
    }

    /// Lets the window stop, pause and watch a running operation.
    public final class Cancellation: @unchecked Sendable {
        private let lock = NSCondition()
        private var cancelled = false, paused = false
        private var finished: Int64 = 0, current: Int64 = 0, total: Int64?
        public init() {}
        public var isCancelled: Bool { lock.withLock { cancelled } }
        /// Also ends a pause, so a paused operation can stop.
        public func cancel() { lock.withLock { cancelled = true; paused = false; lock.broadcast() } }
        public var isPaused: Bool {
            get { lock.withLock { paused } }
            set { lock.withLock { paused = newValue && !cancelled; lock.broadcast() } }
        }

        /// Waits here while paused. True if the work should stop.
        func waitOrStop() -> Bool {
            lock.withLock {
                while paused { lock.wait() }
                return cancelled
            }
        }

        /// Copied bytes so far, and how many there are if that is known.
        public var progress: (done: Int64, total: Int64?) { lock.withLock { (total.map { min(finished + current, $0) } ?? finished + current, total) } }
        func isCopying(_ bytes: Int64) { lock.withLock { current = bytes } }
        func hasCopied(_ bytes: Int64) { lock.withLock { finished += bytes; current = 0 } }
        func expect(_ bytes: Int64?) { lock.withLock { total = bytes } }
    }

    static let partialPrefix = ".cove-partial-"

    private let trashItem: @Sendable (URL) throws -> URL

    public init() {
        self.init(trash: { url in
            var result: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &result)
            guard let result else { throw CocoaError(.fileNoSuchFile) }
            return result as URL
        })
    }

    /// Tests pass their own Trash, so they never touch the real one.
    init(trash: @escaping @Sendable (URL) throws -> URL) { trashItem = trash }

    // MARK: Operations

    public func createFolder(in folder: URL, named name: String) -> Outcome {
        collect(folder) { outcome in
            for candidate in Self.names(for: name, isFolder: true) {
                let url = folder.appending(path: candidate, directoryHint: .isDirectory)
                guard mkdir(Self.path(url), 0o777) == 0 else {
                    if errno == EEXIST { continue }
                    throw Self.error(errno, url)
                }
                outcome.steps.append(.created(url))
                outcome.results.append(url)
                return
            }
        }
    }

    /// A new file with the given content, under a free name.
    public func makeFile(in folder: URL, named name: String, contents: Data) -> Outcome {
        collect(folder) { outcome in
            for candidate in Self.names(for: name, isFolder: false) {
                let url = folder.appending(path: candidate, directoryHint: .notDirectory)
                // Fails if the name is taken, so nothing is overwritten.
                do { try contents.write(to: url, options: .withoutOverwriting) } catch let error as CocoaError where error.code == .fileWriteFileExists { continue }
                outcome.steps.append(.created(url))
                outcome.results.append(url)
                return
            }
        }
    }

    /// Writes edited text. The file is replaced in one go, so a crash or a full disk never leaves half of it, and it keeps
    /// its tags, permissions and creation date. Throws `changedMeanwhile` if it is not the file `stamp` was made of.
    public func save(_ data: Data, to file: URL, unchangedSince stamp: TextFile.Stamp?) throws -> TextFile.Stamp? {
        // A link stays a link.
        let url = file.resolvingSymlinksInPath()
        guard TextFile.Stamp(url) == stamp else { throw Problem.changedMeanwhile }
        guard stamp != nil else {
            do { try data.write(to: url, options: .withoutOverwriting) } catch let error as CocoaError where error.code == .fileWriteFileExists { throw Problem.changedMeanwhile }
            return TextFile.Stamp(url)
        }
        // Replacing would also work on a file that must not be written.
        guard access(Self.path(url), W_OK) == 0 else { throw Self.error(errno, url) }
        let partial = url.deletingLastPathComponent().appending(path: Self.partialPrefix + UUID().uuidString, directoryHint: .notDirectory)
        do {
            try data.write(to: partial, options: .withoutOverwriting)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: partial)
        } catch {
            Self.discardPartialCopy(partial)
            throw error
        }
        return TextFile.Stamp(url)
    }

    /// `typed` is the name as the user sees it, where a slash is allowed and a colon is not.
    public func rename(_ url: URL, to typed: String) -> Outcome {
        collect(url) { outcome in
            let name = try Self.fileName(from: typed)
            guard name != url.lastPathComponent else { return }
            let target = url.deletingLastPathComponent().appending(path: name)
            do {
                try Self.moveWithoutOverwriting(url, to: target)
            } catch CocoaError.fileWriteFileExists {
                throw Problem.nameTaken
            }
            outcome.steps.append(.moved(from: url, to: target))
            outcome.results.append(target)
        }
    }

    /// Renames many items at once: either all of them or none. Names may be swapped among the items.
    public func rename(_ changes: [(url: URL, name: String)]) -> Outcome {
        var outcome = Outcome()
        var open: [(from: URL, to: URL)] = []
        func refuse(_ url: URL, _ error: any Error) { outcome.failures.append(Failure(url: url, error: error)) }

        // Check everything before touching anything.
        let ownPaths = Set(changes.map { Self.path($0.url).lowercased() })
        var targets = Set<String>()
        for change in changes {
            do {
                let target = change.url.deletingLastPathComponent().appending(path: try Self.fileName(from: change.name))
                let key = Self.path(target).lowercased()
                if !targets.insert(key).inserted || (Self.exists(target) && !ownPaths.contains(key)) { throw Problem.nameTaken }
                if target.lastPathComponent != change.url.lastPathComponent { open.append((change.url, target)) }
            } catch {
                refuse(change.url, error)
            }
        }
        guard outcome.failures.isEmpty else { return outcome }
        let results = open.map(\.to)
        var spares = Set<URL>()

        do {
            while !open.isEmpty {
                // Take whatever has a free name now. That frees the next one.
                if let index = open.firstIndex(where: { !Self.exists($0.to) || Self.differsOnlyInCase($0.from, $0.to) }) {
                    let (from, to) = open.remove(at: index)
                    do { try Self.moveWithoutOverwriting(from, to: to) } catch { refuse(from, error); throw error }
                    outcome.steps.append(.moved(from: from, to: to))
                } else {
                    // Only swaps are left. Park one item under a spare name next to it.
                    // Once each is enough. Whatever is in the way then is none of these items.
                    guard let index = open.firstIndex(where: { !spares.contains($0.from) }) else { refuse(open[0].from, Problem.nameTaken); throw Problem.nameTaken }
                    let from = open[index].from
                    let parked = from.deletingLastPathComponent().appending(path: "\(UUID().uuidString.prefix(8)) \(from.lastPathComponent)".prefixed(toBytes: 255))
                    do { try Self.moveWithoutOverwriting(from, to: parked) } catch { refuse(from, error); throw error }
                    outcome.steps.append(.moved(from: from, to: parked))
                    open[index].from = parked
                    spares.insert(parked)
                }
            }
            outcome.results = results
        } catch {
            // Put back what was already renamed. Anything that cannot be put back stays undoable.
            let undone = reverse(outcome.steps)
            outcome.steps = undone.failures.isEmpty ? [] : outcome.steps
        }
        return outcome
    }

    /// Makes a folder of Cove's own, for example the place where a cloud drive appears.
    public static func makeFolder(_ folder: URL) throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    /// An empty place where a drive appears. Without the drive nothing can be put there, where it would be hidden later.
    static func makeLockedPlace(_ folder: URL) throws {
        try makeFolder(folder.deletingLastPathComponent())
        if !exists(folder) { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o500]) }
    }

    /// An empty folder among the temporary files, which macOS clears by itself.
    public static func makeTemporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Cove/\(UUID().uuidString)", directoryHint: .isDirectory)
        try makeFolder(folder)
        return folder
    }

    // MARK: Tags, permissions and lock

    /// Gives each item its own new value. `new` gets the item and returns nil to leave it alone.
    public func change(_ urls: [URL], _ new: @Sendable (URL) -> Attribute?) -> Outcome {
        each(urls, Cancellation()) { url, outcome in
            guard let value = new(url), let step = try Self.apply(value, to: url) else { return }
            outcome.steps.append(step)
            outcome.results.append(url)
        }
    }

    private static func apply(_ value: Attribute, to url: URL) throws -> Step? {
        guard let info = info(url) else { throw error(ENOENT, url) }
        let path = path(url), old: Attribute
        var result: Int32 = 0
        switch value {
        case .tags(let tags):
            old = .tags(Tag.of(url))
            guard old != value else { return nil }
            result = write(tags, to: path)
        case .mode(let mode):
            old = .mode(info.st_mode & 0o7777)
            guard old != value else { return nil }
            result = lchmod(path, mode)
        case .locked(let locked):
            old = .locked(info.st_flags & UInt32(UF_IMMUTABLE) != 0)
            guard old != value else { return nil }
            result = lchflags(path, locked ? info.st_flags | UInt32(UF_IMMUTABLE) : info.st_flags & ~UInt32(UF_IMMUTABLE))
        }
        if result != 0 { throw error(errno, url) }
        return .changed(url, from: old, to: value)
    }

    /// Writes tags the way Finder does: the list itself, and the last color for older programs.
    private static func write(_ tags: [Tag], to path: String) -> Int32 {
        if tags.isEmpty {
            if removexattr(path, Tag.attribute, XATTR_NOFOLLOW) != 0, errno != ENOATTR { return -1 }
        } else {
            let entries = tags.map { "\($0.name)\n\($0.color.rawValue)" }
            guard let data = try? PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0) else { errno = EINVAL; return -1 }
            if data.withUnsafeBytes({ setxattr(path, Tag.attribute, $0.baseAddress, data.count, 0, XATTR_NOFOLLOW) }) != 0 { return -1 }
        }
        var facts = [UInt8](repeating: 0, count: 32)
        let hadFacts = getxattr(path, "com.apple.FinderInfo", &facts, 32, 0, XATTR_NOFOLLOW) == 32
        let color = tags.last { $0.color != .none }?.color ?? .none
        facts[9] = facts[9] & ~0b1110 | UInt8(color.rawValue) << 1
        if facts.allSatisfy({ $0 == 0 }) { if hadFacts { removexattr(path, "com.apple.FinderInfo", XATTR_NOFOLLOW) } }
        else { setxattr(path, "com.apple.FinderInfo", &facts, 32, 0, XATTR_NOFOLLOW) }
        return 0
    }

    // MARK: Archives

    private static let archiveEndings: Set<String> = ["zip", "tar", "tgz", "tbz", "tbz2", "txz", "gz", "bz2", "xz", "7z", "rar", "cpio", "xar"]

    /// Whether an item can be unpacked. A lone ".gz" is a compressed file, not an archive.
    public static func isArchive(_ url: URL) -> Bool {
        let ending = url.pathExtension.lowercased()
        guard ["gz", "bz2", "xz"].contains(ending) else { return archiveEndings.contains(ending) }
        return url.deletingPathExtension().pathExtension.lowercased() == "tar"
    }

    /// Packs items from one folder into a new Zip file beside them.
    public func compress(_ urls: [URL], in folder: URL, named name: String, cancellation: Cancellation = .init()) -> Outcome {
        collect(folder) { outcome in
            let partial = folder.appending(path: Self.partialPrefix + UUID().uuidString, directoryHint: .notDirectory)
            do {
                // Names start with "./", so that none is taken for an option.
                try Self.pack(["--no-mac-metadata", "--format", "zip", "-cf", Self.path(partial), "-C", Self.path(folder)] + urls.map { "./" + $0.lastPathComponent }, cancellation)
                let placed = try Self.moveToFirstFree(partial, in: folder, names: Self.names(for: name + ".zip", isFolder: false))
                outcome.steps.append(.created(placed))
                outcome.results.append(placed)
            } catch {
                Self.discardPartialCopy(partial)
                if error is CancellationError { outcome.wasCancelled = true } else { throw error }
            }
        }
    }

    /// Unpacks archives beside themselves. One item inside comes out alone, several come in a folder named like the archive.
    public func extract(_ archives: [URL], cancellation: Cancellation = .init(), progress: @Sendable (Int, URL) -> Void = { _, _ in }) -> Outcome {
        each(archives, cancellation, progress) { archive, outcome in
            let folder = archive.deletingLastPathComponent()
            let partial = folder.appending(path: Self.partialPrefix + UUID().uuidString, directoryHint: .isDirectory)
            defer { Self.discardPartialCopy(partial) }
            guard mkdir(Self.path(partial), 0o777) == 0 else { throw Self.error(errno, folder) }
            try Self.unpack(archive, to: partial, cancellation)
            let inside = try FileManager.default.contentsOfDirectory(at: partial, includingPropertiesForKeys: nil)
            guard !inside.isEmpty else { throw Problem.archiveUnreadable }
            var name = archive.deletingPathExtension()
            if name.pathExtension.lowercased() == "tar" { name.deletePathExtension() }
            let isSingle = inside.count == 1, item = isSingle ? inside[0] : partial
            let names = Self.names(for: isSingle ? item.lastPathComponent : name.lastPathComponent, isFolder: !isSingle || Self.isPlainFolder(item))
            let placed = try Self.moveToFirstFree(item, in: folder, names: names)
            outcome.steps.append(.created(placed))
            outcome.results.append(placed)
        }
    }

    /// Lists what is inside. Changes nothing. Blocking.
    public static func contents(of archive: URL) throws -> [ArchiveItem] {
        let process = Process(), output = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/bsdtar")
        process.arguments = ["-cf", "-", "--format=mtree", "--options=mtree:!all,mtree:type,mtree:size,mtree:time", "@" + path(archive)]
        process.environment = ["LC_ALL": "en_US.UTF-8"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let list = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let items = try ArchiveItem.tree(fromList: String(decoding: list, as: UTF8.self))
        guard process.terminationStatus == 0 || !items.isEmpty else { throw Problem.archiveUnreadable }
        return items
    }

    /// Unpacks only some items, into a temporary folder. The results are in the order of the paths. Blocking.
    /// Copies for looking at can't be changed, so nobody writes into one and loses it.
    public static func takeOut(_ paths: [String], from archive: URL, forLooking: Bool = false, cancellation: Cancellation = .init()) throws -> [URL] {
        var folder = try makeTemporaryFolder()
        do {
            // Names are patterns here, so their special letters need a mark.
            var patterns = paths.map { $0.replacing(/[\\*?\[\]]/) { "\\" + $0.output } }
            func take() throws { try pack(["-xf", path(archive), "-C", path(folder), "--"] + patterns, cancellation) }
            do { try take() } catch Problem.archiveUnreadable {
                // Some programs begin names with a slash. It is not shown and never followed, but asked for it has to be.
                let missing = paths.indices.filter { !exists(folder.appending(path: paths[$0])) }
                guard !missing.isEmpty else { throw Problem.archiveUnreadable }
                for index in missing { patterns[index] = "/" + patterns[index] }
                discardTemporaryFolder(folder)
                folder = try makeTemporaryFolder()
                try take()
            }
            passOnQuarantine(from: archive, to: folder)
            let items = paths.map { folder.appending(path: $0) }
            guard items.allSatisfy(exists) else { throw Problem.archiveUnreadable }
            // Only the item itself: a link may lead to a file of the user.
            if forLooking { for item in items { lchmod(path(item), 0o444) } }
            return items
        } catch {
            discardTemporaryFolder(folder)
            throw error
        }
    }

    /// Puts something from a temporary folder where it was dropped. Never replaces anything.
    public static func handOver(_ item: URL, to place: URL) throws { try FileManager.default.moveItem(at: item, to: place) }

    /// Copies something into a folder that makeTemporaryFolder made. Never replaces anything.
    static func copyAside(_ item: URL, to place: URL) throws { try FileManager.default.copyItem(at: item, to: place) }

    /// Only for what makeTemporaryFolder made.
    public static func discardTemporaryFolder(_ folder: URL) {
        let parent = FileManager.default.temporaryDirectory.appending(path: "Cove", directoryHint: .isDirectory).standardizedFileURL.path
        guard folder.standardizedFileURL.deletingLastPathComponent().path == parent, UUID(uuidString: folder.lastPathComponent) != nil else { return }
        try? discardAside(folder)
    }

    /// Gives something Cove made itself the name of an unfinished copy, and clears it as one.
    private static func discardAside(_ item: URL, beside place: URL? = nil) throws {
        let aside = (place ?? item).deletingLastPathComponent().appending(path: partialPrefix + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: item, to: aside)
        discardPartialCopy(aside)
    }

    /// Unpacks everything into a new folder, as fast as it goes.
    private static func unpack(_ archive: URL, to partial: URL, _ cancellation: Cancellation) throws {
        let isZip = archive.pathExtension.lowercased() == "zip"
        if isZip {
            // Many files at once. Unusual archives and broken ones are left to Apple's tool, which starts afresh.
            do {
                try unpackAtOnce(ZipFile(archive), quarantine: quarantine(of: archive), to: partial, cancellation)
                return
            } catch is ZipFile.Damaged {
                throw Problem.archiveUnreadable
            } catch is ZipFile.Unusual {
                discardPartialCopy(partial)
                guard mkdir(path(partial), 0o777) == 0 else { throw error(errno, partial) }
            }
        }
        try pack(isZip ? ["-x", "-k", path(archive), path(partial)] : ["-xf", path(archive), "-C", path(partial)], cancellation, ditto: isZip)
        passOnQuarantine(from: archive, to: partial)
    }

    /// Links come last, so nothing is ever written through one. Every file has to be new.
    private static func unpackAtOnce(_ zip: ZipFile, quarantine: [UInt8], to folder: URL, _ cancellation: Cancellation) throws {
        let root = path(folder).hasSuffix("/") ? path(folder) : path(folder) + "/", isExtra = { (name: String) in name.utf8.starts(with: "__MACOSX/".utf8) }
        var folders = Set<String>()
        for entry in zip.entries {
            var parts = ZipFile.parts(entry.name)
            if !entry.isFolder { parts.removeLast() }
            while !parts.isEmpty, folders.insert(parts.joined(separator: "/")).inserted { parts.removeLast() }
        }
        // Shorter names first, so each folder is made before what is in it.
        for name in folders.sorted() where mkdir(root + name, 0o777) != 0 { throw ZipFile.Unusual() }

        // The largest first, so no thread is left alone with one at the end.
        let files = zip.entries.filter { !$0.isFolder && !$0.isLink }.sorted { $0.size > $1.size }
        let state = Mutex<(next: Int, problem: (any Error)?)>((0, nil))
        let threads = min(max(2, ProcessInfo.processInfo.activeProcessorCount), 8, max(1, files.count))
        DispatchQueue.concurrentPerform(iterations: threads) { _ in
            let buffers = ZipFile.Buffers()
            while let entry = state.withLock({ state -> ZipFile.Entry? in
                guard state.problem == nil, state.next < files.count else { return nil }
                defer { state.next += 1 }
                return files[state.next]
            }) {
                do {
                    let target = open(root + entry.name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o666)
                    // Names that differ only in case, for example.
                    guard target >= 0 else { throw errno == ENOSPC ? error(errno, folder) : ZipFile.Unusual() }
                    defer { close(target) }
                    try zip.unpack(entry, buffers) { piece in
                        if cancellation.waitOrStop() { throw CancellationError() }
                        var rest = piece
                        while !rest.isEmpty {
                            let wrote = Darwin.write(target, rest.baseAddress, rest.count)
                            guard wrote > 0 else { throw error(errno, folder) }
                            rest = UnsafeRawBufferPointer(rebasing: rest[wrote...])
                        }
                    }
                    if !quarantine.isEmpty { fsetxattr(target, "com.apple.quarantine", quarantine, quarantine.count, 0, 0) }
                    if let date = entry.date { var times = [timespec(date), timespec(date)]; futimens(target, &times) }
                    if entry.mode & 0o777 != 0 { fchmod(target, entry.mode & 0o777) }
                } catch {
                    state.withLock { if $0.problem == nil { $0.problem = error } }
                }
            }
        }
        if let problem = state.withLock({ $0.problem }) { throw problem }
        if cancellation.waitOrStop() { throw CancellationError() }

        // Finder keeps tags and the like in files of their own. They go back to where they belong.
        // This comes before the links, so that no way leads out of the folder yet.
        var extras: [String: String] = [:]
        for entry in zip.entries where isExtra(entry.name) && !entry.isFolder && !entry.isLink {
            let parts = ZipFile.parts(entry.name).dropFirst()
            guard let last = parts.last, last.utf8.starts(with: "._".utf8) else { continue }
            let name = String(decoding: last.utf8.dropFirst(2), as: UTF8.self)
            guard !["", ".", ".."].contains(name) else { continue }
            extras[(parts.dropLast() + [name]).joined(separator: "/")] = entry.name
        }
        func putBack(_ extra: String, to owner: String) {
            let owner = root + owner
            var info = stat()
            guard lstat(owner, &info) == 0 else { return }
            let mode = info.st_mode & 0o777, times = [info.st_atimespec, info.st_mtimespec]
            if mode & 0o200 == 0 { lchmod(owner, mode | 0o200) }
            copyfile(root + extra, owner, nil, copyfile_flags_t(COPYFILE_UNPACK | COPYFILE_XATTR | COPYFILE_ACL | COPYFILE_NOFOLLOW))
            if !quarantine.isEmpty { setxattr(owner, "com.apple.quarantine", quarantine, quarantine.count, 0, XATTR_NOFOLLOW) }
            lchmod(owner, mode)
            utimensat(AT_FDCWD, owner, times, AT_SYMLINK_NOFOLLOW)
        }
        for (owner, extra) in extras { putBack(extra, to: owner) }

        let buffers = ZipFile.Buffers()
        for entry in zip.entries where entry.isLink {
            guard entry.size < Int(PATH_MAX) else { throw ZipFile.Unusual() }
            var target: [UInt8] = []
            try zip.unpack(entry, buffers) { target += $0 }
            guard symlink(String(decoding: target, as: UTF8.self), root + entry.name) == 0 else { throw ZipFile.Unusual() }
            if !quarantine.isEmpty { setxattr(root + entry.name, "com.apple.quarantine", quarantine, quarantine.count, 0, XATTR_NOFOLLOW) }
            // A link stands in a real folder, and only the link itself is touched.
            if let extra = extras[entry.name] { putBack(extra, to: entry.name) }
        }
        if folders.contains("__MACOSX") { try discardAside(folder.appending(path: "__MACOSX", directoryHint: .isDirectory), beside: folder) }
        // Folders last, from the inside out: filling them changes their date, and some may be read-only.
        for entry in zip.entries.filter({ $0.isFolder && !isExtra($0.name) }).sorted(by: { $0.name > $1.name }) {
            if !quarantine.isEmpty { setxattr(root + entry.name, "com.apple.quarantine", quarantine, quarantine.count, 0, 0) }
            if let date = entry.date { utimensat(AT_FDCWD, root + entry.name, [timespec(date), timespec(date)], 0) }
            if entry.mode & 0o777 != 0 { chmod(root + entry.name, entry.mode & 0o777) }
        }
    }

    private static func timespec(_ date: Date) -> Darwin.timespec { Darwin.timespec(tv_sec: Int(date.timeIntervalSince1970.rounded(.down)), tv_nsec: 0) }

    /// Runs Apple's own packing tools, and stops or pauses them with the operation.
    private static func pack(_ arguments: [String], _ cancellation: Cancellation, ditto: Bool = false) throws {
        let process = Process()
        process.executableURL = URL(filePath: ditto ? "/usr/bin/ditto" : "/usr/bin/bsdtar")
        process.arguments = arguments
        // Names in archives are written as UTF-8 only in such a language.
        process.environment = ["LC_ALL": "en_US.UTF-8"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        var isSuspended = false
        while process.isRunning {
            if cancellation.isCancelled {
                if isSuspended { process.resume() }
                process.terminate()
                process.waitUntilExit()
                throw CancellationError()
            }
            if cancellation.isPaused != isSuspended { isSuspended = isSuspended ? !process.resume() : process.suspend() }
            usleep(20_000)
        }
        guard process.terminationStatus == 0 else { throw Problem.archiveUnreadable }
    }

    /// What came from the internet still counts as such after unpacking, so macOS checks programs before they open.
    private static func passOnQuarantine(from archive: URL, to folder: URL) {
        let value = quarantine(of: archive)
        guard !value.isEmpty, let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return }
        for case let item as URL in walk {
            let path = path(item)
            func mark() -> Bool { setxattr(path, "com.apple.quarantine", value, value.count, 0, XATTR_NOFOLLOW) == 0 }
            guard !mark(), let info = info(item) else { continue }
            // Read-only things take no mark, so they are opened for a moment.
            lchflags(path, info.st_flags & ~UInt32(UF_IMMUTABLE | UF_APPEND))
            lchmod(path, info.st_mode & 0o7777 | 0o200)
            _ = mark()
            lchmod(path, info.st_mode & 0o7777)
            lchflags(path, info.st_flags)
        }
    }

    /// Empty if the file didn't come from the internet.
    private static func quarantine(of archive: URL) -> [UInt8] {
        let name = "com.apple.quarantine", size = getxattr(path(archive), name, nil, 0, 0, 0)
        guard size > 0 else { return [] }
        var value = [UInt8](repeating: 0, count: size)
        return getxattr(path(archive), name, &value, size, 0, 0) == size ? value : []
    }

    /// Unpacks an archive into an empty folder.
    static func unzip(_ archive: URL, to folder: URL) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archive.path, folder.path]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
    }

    /// Lets a new version of Cove and the one in use change places in a single step, so there is always a whole app.
    /// The old one ends up among the temporary files, which macOS clears by itself.
    public static func exchange(_ app: URL, with new: URL) throws {
        if renamex_np(path(new), path(app), UInt32(RENAME_SWAP)) != 0 { throw error(errno, app) }
    }

    /// Opens an app again as soon as this process has ended.
    public static func reopen(_ app: URL) {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open \"$2\"", "sh", "\(getpid())", app.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    /// Starts rclone for cloud drives. Only to list, set up and connect them: rclone can also delete, and Cove never lets it.
    static func rclone(_ tool: URL, _ arguments: [String], environment: [String: String] = [:], output: Pipe? = nil, messages: Pipe? = nil) throws -> Process {
        guard let command = arguments.first, ["listremotes", "nfsmount", "rcd"].contains(command) else { throw CocoaError(.featureUnsupported) }
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output ?? FileHandle.nullDevice
        process.standardError = messages ?? FileHandle.nullDevice
        try process.run()
        return process
    }

    /// Ejects a disk, like Finder. Throws the reason if it is still in use.
    public static func eject(_ disk: URL) throws { try NSWorkspace.shared.unmountAndEjectDevice(at: disk) }

    /// Moves things from the Trash to where they were. A folder that is gone by now is made again.
    /// Nothing is replaced: if the name is taken, the item gets a new one, or stays in the Trash.
    public func putBack(_ items: [(trash: URL, original: URL)], renaming: Bool, cancellation: Cancellation = .init()) -> Outcome {
        let places = Dictionary(items.map { ($0.trash, $0.original) }, uniquingKeysWith: { first, _ in first })
        return each(items.map(\.trash), cancellation) { url, outcome in
            guard let original = places[url] else { return }
            let folder = original.deletingLastPathComponent(), name = original.lastPathComponent
            guard !name.isEmpty, name != "..", name != "." else { throw Problem.nameNotAllowed }
            var missing: [URL] = [], parent = folder
            while !Self.exists(parent), parent.path != "/" { missing.append(parent); parent.deleteLastPathComponent() }
            for folder in missing.reversed() {
                if mkdir(Self.path(folder), 0o777) != 0 { throw Self.error(errno, folder) }
                outcome.steps.append(.created(folder))
            }
            let names = renaming ? Self.names(for: name, isFolder: Self.isPlainFolder(url)) : [name]
            let placed = try Self.moveToFirstFree(url, in: folder, names: names)
            outcome.steps.append(.moved(from: url, to: placed))
            outcome.results.append(placed)
        }
    }

    public func moveToTrash(_ urls: [URL], cancellation: Cancellation = .init()) -> Outcome {
        each(urls, cancellation) { url, outcome in
            outcome.steps.append(.trashed(original: url, trash: try trashItem(url)))
        }
    }

    /// Deletes items on a connected cloud drive. There is no way back, so ask the user first.
    /// Everything that is not inside a drive in the folder `drives` is refused.
    public func deleteForGood(
        _ urls: [URL], drives: URL, cancellation: Cancellation = .init(),
        progress: @Sendable (Int, URL) -> Void = { _, _ in }
    ) -> Outcome {
        each(urls, cancellation, progress) { url, _ in
            // The real folder counts, not the way to it. A drive itself lies in a folder on this Mac, so it is refused too.
            let folder = URL(filePath: DirectoryReader.canonicalPath(url.deletingLastPathComponent()), directoryHint: .isDirectory), name = url.lastPathComponent
            guard !["", "/", ".", ".."].contains(name), Self.isOnDrive(folder, drives) else { throw Problem.notOnCloudDrive }
            let item = folder.appending(path: name, directoryHint: .notDirectory)
            guard Self.exists(item) else { throw Self.error(ENOENT, item) }
            guard Self.device(item) == Self.device(folder) else { throw Problem.notOnCloudDrive }
            try FileManager.default.removeItem(at: item)
        }
    }

    public func duplicate(
        _ urls: [URL], copyWord: String, cancellation: Cancellation = .init(),
        progress: @Sendable (Int, URL) -> Void = { _, _ in }
    ) -> Outcome {
        each(urls, cancellation, progress) { url, outcome in
            try place(url, in: url.deletingLastPathComponent(), move: false, choice: .keepBoth, copyWord, cancellation, &outcome)
        }
    }

    /// The items whose name is already taken in the folder.
    public static func conflicts(_ urls: [URL], in folder: URL) -> [URL] {
        urls.filter { url in
            exists(folder.appending(path: url.lastPathComponent)) && !isSame(url.deletingLastPathComponent(), folder)
        }
    }

    /// Whether bytes really have to be copied. Moving on one disk and cloning are done at once.
    public static func takesTime(_ urls: [URL], to folder: URL, move: Bool) -> Bool {
        guard let target = disk(of: folder) else { return false }
        if urls.contains(where: { device($0) != target }) { return true }
        return !move && (try? folder.resolvingSymlinksInPath().resourceValues(forKeys: [.volumeSupportsFileCloningKey]))?.volumeSupportsFileCloning != true
    }

    /// Whether moving them there needs no copying.
    public static func areOnDisk(of folder: URL, _ urls: [URL]) -> Bool {
        guard let target = disk(of: folder) else { return false }
        return urls.allSatisfy { device($0) == target }
    }

    /// Counts beside the copying, so that nothing has to wait for it.
    private static func count(_ urls: [URL], _ cancellation: Cancellation) {
        cancellation.expect(nil)
        DispatchQueue.global(qos: .utility).async {
            var total: Int64 = 0
            for url in urls {
                guard let size = FolderSize.measure(url, countingEachName: true, cancellation: cancellation) else { return }
                total += size.bytes
            }
            cancellation.expect(total)
        }
    }

    /// Copies or moves items into a folder. Name clashes without a choice keep both.
    public func transfer(
        _ urls: [URL], to folder: URL, move: Bool, choices: [URL: Choice] = [:], copyWord: String,
        cancellation: Cancellation = .init(), progress: @Sendable (Int, URL) -> Void = { _, _ in }
    ) -> Outcome {
        if Self.takesTime(urls, to: folder, move: move) { Self.count(urls, cancellation) }
        return each(urls, cancellation, progress) { url, outcome in
            try place(url, in: folder, move: move, choice: choices[url] ?? .keepBoth, copyWord, cancellation, &outcome)
        }
    }

    /// Reverses steps, last one first. The outcome holds the steps that would redo them.
    public func reverse(_ steps: [Step]) -> Outcome {
        var outcome = Outcome()
        for step in steps.reversed() {
            do {
                switch step {
                case .created(let url):
                    outcome.steps.append(.trashed(original: url, trash: try trashItem(url)))
                case .moved(let from, let to):
                    try relocate(to, to: from)
                    outcome.steps.append(.moved(from: to, to: from))
                    outcome.results.append(from)
                case .trashed(let original, let trash):
                    try relocate(trash, to: original)
                    outcome.steps.append(.created(original))
                    outcome.results.append(original)
                case .changed(let url, let before, _):
                    if let step = try Self.apply(before, to: url) { outcome.steps.append(step) }
                    outcome.results.append(url)
                }
            } catch {
                let url = switch step {
                case .created(let url), .changed(let url, _, _): url
                case .moved(let from, _): from
                case .trashed(let original, _): original
                }
                outcome.failures.append(Failure(url: url, error: error))
            }
        }
        return outcome
    }

    // MARK: Placing one item

    private func place(
        _ source: URL, in folder: URL, move: Bool, choice: Choice, _ copyWord: String,
        _ cancellation: Cancellation, _ outcome: inout Outcome
    ) throws {
        guard Self.exists(source) else { throw Self.error(ENOENT, source) }
        // A folder cannot go into itself or anything below it.
        guard !Self.isSameOrInside(folder, source) else { throw Problem.intoItself }

        let sameFolder = Self.isSame(source.deletingLastPathComponent(), folder)
        if move && sameFolder { return }

        let name = source.lastPathComponent
        let target = folder.appending(path: name)
        let isTaken = Self.exists(target)
        var names = Self.names(for: name, isFolder: Self.isPlainFolder(source), copyWord: sameFolder ? copyWord : nil)
        var isReplacing = false
        // An item placed a moment ago by this same operation is never replaced or skipped.
        // Most disks take "A.txt" and "a.txt" for the same name, so the one on the disk counts.
        let there = isTaken ? (try? target.resourceValues(forKeys: [.nameKey]))?.name.map { folder.appending(path: $0) } ?? target : target
        let isOwnResult = outcome.results.contains { Self.path($0) == Self.path(there) }
        if isTaken && !sameFolder && !isOwnResult {
            switch choice {
            case .skip: return
            case .keepBoth: break
            case .replace:
                // Replacing a folder that holds the source would throw the source away with it.
                guard !Self.isSameOrInside(source, target) else { throw Problem.wouldReplaceItsOwnFolder }
                isReplacing = true
            }
        }
        if sameFolder { names.removeFirst() }

        let staysOnDisk = Self.device(source) == Self.disk(of: folder)
        // Copy first, so a failed copy leaves everything as it was.
        let item = move && staysOnDisk ? source : try makePartialCopy(of: source, in: folder, cancellation)
        let isPartial = item != source

        var replaced: Step?
        let placed: URL
        do {
            if isReplacing { replaced = .trashed(original: target, trash: try trashItem(target)) }
            placed = try Self.moveToFirstFree(item, in: folder, names: names)
        } catch {
            if isPartial { Self.discardPartialCopy(item) }
            if case .trashed(let original, let trash)? = replaced {
                do { try relocate(trash, to: original) } catch { outcome.steps.append(replaced!) }
            }
            throw error
        }

        if let replaced { outcome.steps.append(replaced) }
        outcome.steps.append(isPartial ? .created(placed) : .moved(from: source, to: placed))
        outcome.results.append(placed)

        if move && isPartial {
            do {
                outcome.steps.append(.trashed(original: source, trash: try trashItem(source)))
            } catch {
                throw Problem.originalKept
            }
        }
    }

    /// Moves an item to an exact place, also between disks. Used by undo.
    private func relocate(_ source: URL, to target: URL) throws {
        let folder = target.deletingLastPathComponent()
        guard Self.exists(source) else { throw Self.error(ENOENT, source) }
        guard !Self.exists(target) || Self.differsOnlyInCase(source, target) else { throw Problem.nameTaken }
        if Self.device(source) == Self.disk(of: folder) {
            try Self.moveWithoutOverwriting(source, to: target)
        } else {
            let partial = try makePartialCopy(of: source, in: folder, Cancellation())
            do {
                try Self.moveWithoutOverwriting(partial, to: target)
            } catch {
                Self.discardPartialCopy(partial)
                throw error
            }
            _ = try trashItem(source)
        }
    }

    // MARK: Copying

    /// Copies next to the final place under a hidden name, so a half-finished copy never looks complete.
    private func makePartialCopy(of source: URL, in folder: URL, _ cancellation: Cancellation) throws -> URL {
        let partial = folder.appending(path: Self.partialPrefix + UUID().uuidString)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }

        let callback: copyfile_callback_t = { what, stage, state, source, _, context in
            guard let context else { return COPYFILE_CONTINUE }
            if FileOperations.follow(Unmanaged<Cancellation>.fromOpaque(context).takeUnretainedValue(), what, stage, state, source) { return COPYFILE_QUIT }
            return stage == COPYFILE_ERR ? COPYFILE_QUIT : COPYFILE_CONTINUE
        }
        // Cloud drives have no room for extras such as Finder tags. The file itself still has to arrive complete.
        let withoutExtras: copyfile_callback_t = { what, stage, state, source, _, context in
            guard let context else { return COPYFILE_CONTINUE }
            if FileOperations.follow(Unmanaged<Cancellation>.fromOpaque(context).takeUnretainedValue(), what, stage, state, source) { return COPYFILE_QUIT }
            return stage == COPYFILE_ERR && what != COPYFILE_COPY_XATTR ? COPYFILE_QUIT : COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(Self.isNetworkFileSystem(folder) ? withoutExtras : callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(cancellation).toOpaque())

        let flags = copyfile_flags_t(COPYFILE_CLONE) | copyfile_flags_t(COPYFILE_RECURSIVE) | copyfile_flags_t(COPYFILE_NOFOLLOW)
        let result = withExtendedLifetime(cancellation) { copyfile(Self.path(source), Self.path(partial), state, flags) }
        let code = errno
        if result != 0 || cancellation.isCancelled {
            Self.discardPartialCopy(partial)
            if cancellation.isCancelled { throw CancellationError() }
            throw Self.error(code, source)
        }
        return partial
    }

    /// Notes how far a copy is, and waits here while it is paused. True if it should stop.
    private static func follow(_ cancellation: Cancellation, _ what: Int32, _ stage: Int32, _ state: copyfile_state_t?, _ source: UnsafePointer<CChar>?) -> Bool {
        if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS {
            var bytes: off_t = 0
            copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &bytes)
            cancellation.isCopying(bytes)
        } else if what == COPYFILE_RECURSE_FILE, stage == COPYFILE_FINISH, let source {
            var info = stat()
            if lstat(source, &info) == 0, info.st_mode & S_IFMT == S_IFREG { cancellation.hasCopied(Int64(info.st_size)) }
        }
        return cancellation.waitOrStop()
    }

    /// NFS, which is also how cloud drives are connected.
    private static func isNetworkFileSystem(_ folder: URL) -> Bool {
        var info = statfs()
        guard statfs(path(folder), &info) == 0 else { return false }
        return withUnsafePointer(to: &info.f_fstypename) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { strcmp($0, "nfs") == 0 } }
    }

    /// Whether the folder is on a drive that is connected inside `drives` right now.
    private static func isOnDrive(_ folder: URL, _ drives: URL) -> Bool {
        var info = statfs()
        guard isNetworkFileSystem(folder), statfs(path(folder), &info) == 0 else { return false }
        let mount = withUnsafePointer(to: &info.f_mntonname) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
        return (mount as NSString).deletingLastPathComponent == DirectoryReader.canonicalPath(drives)
    }

    /// The only thing deleted on this Mac: Cove's own unfinished copy, recognised by its name.
    private static func discardPartialCopy(_ url: URL) {
        guard url.lastPathComponent.hasPrefix(partialPrefix), exists(url) else { return }
        func isRemoved() -> Bool { (try? FileManager.default.removeItem(at: url)) != nil }
        if isRemoved() { return }
        // Locked files and closed folders were copied as such. In this copy nobody needs that any more.
        guard let start = strdup(path(url)) else { return }
        defer { free(start) }
        var paths: [UnsafeMutablePointer<CChar>?] = [start, nil]
        guard let walk = fts_open(&paths, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return }
        let nothing = acl_init(1)
        while let entry = fts_read(walk) {
            let kind = Int32(entry.pointee.fts_info)
            guard kind != FTS_DP, let place = entry.pointee.fts_accpath else { continue }
            if let flags = entry.pointee.fts_statp?.pointee.st_flags, flags & UInt32(UF_IMMUTABLE | UF_APPEND) != 0 { lchflags(place, flags & ~UInt32(UF_IMMUTABLE | UF_APPEND)) }
            if let nothing { acl_set_link_np(place, ACL_TYPE_EXTENDED, nothing) }
            if kind == FTS_D { lchmod(place, 0o700) }
        }
        if let nothing { acl_free(UnsafeMutableRawPointer(nothing)) }
        fts_close(walk)
        _ = isRemoved()
    }

    // MARK: Moving without overwriting

    private static func moveToFirstFree(_ item: URL, in folder: URL, names: some Sequence<String>) throws -> URL {
        for name in names {
            let target = folder.appending(path: name)
            do {
                try moveWithoutOverwriting(item, to: target)
                return target
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw Problem.nameTaken
    }

    static func moveWithoutOverwriting(_ source: URL, to target: URL) throws {
        // A locked file refuses to be moved. Cove's own fresh copy may be unlocked for a moment.
        // So does a read-only folder that goes to another one, like one just unpacked.
        var info = stat()
        let isOwn = (source.lastPathComponent.hasPrefix(partialPrefix) || source.deletingLastPathComponent().lastPathComponent.hasPrefix(partialPrefix)) && lstat(path(source), &info) == 0
        let isLocked = isOwn && info.st_flags & UInt32(UF_IMMUTABLE) != 0, isClosed = isOwn && info.st_mode & S_IFMT == S_IFDIR && info.st_mode & 0o200 == 0
        if isLocked { lchflags(path(source), info.st_flags & ~UInt32(UF_IMMUTABLE)) }
        if isClosed { lchmod(path(source), info.st_mode & 0o7777 | 0o200) }
        defer {
            let place = path(exists(source) ? source : target)
            if isClosed { lchmod(place, info.st_mode & 0o7777) }
            if isLocked { lchflags(place, info.st_flags) }
        }

        if renamex_np(path(source), path(target), UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        switch code {
        case EEXIST where differsOnlyInCase(source, target):
            if Darwin.rename(path(source), path(target)) != 0 { throw error(errno, source) }
        case ENOTSUP, EINVAL:
            // Some disks cannot check and move in one go. FileManager also refuses to overwrite.
            if exists(target) && !differsOnlyInCase(source, target) { throw error(EEXIST, target) }
            try FileManager.default.moveItem(at: source, to: target)
        default:
            throw error(code, source)
        }
    }

    // MARK: Names

    static func fileName(from typed: String) throws -> String {
        guard !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Problem.nameEmpty }
        guard !typed.contains(":"), !typed.contains("\0"), typed != ".", typed != ".." else { throw Problem.nameNotAllowed }
        let name = typed.replacing("/", with: ":")
        guard name.utf8.count <= 255 else { throw Problem.nameTooLong }
        return name
    }

    /// "Plan.pdf", "Plan 2.pdf", … or with a copy word "Plan.pdf", "Plan copy.pdf", "Plan copy 2.pdf", …
    static func names(for name: String, isFolder: Bool, copyWord: String? = nil) -> [String] {
        let ending = isFolder ? "" : (name as NSString).pathExtension
        let stem = ending.isEmpty ? name : (name as NSString).deletingPathExtension
        let tail = ending.isEmpty ? "" : "." + ending
        let base = copyWord.map { "\(stem) \($0)" } ?? stem
        let numbered = (2...9999).map { "\(base) \($0)\(tail)" }
        return [name] + (copyWord == nil ? [] : [base + tail]) + numbered
    }

    // MARK: Looking

    private static func path(_ url: URL) -> String {
        var path = url.path(percentEncoded: false)
        // With a trailing slash, the system would follow a link instead of touching the link itself.
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    private static func info(_ url: URL) -> stat? {
        var info = stat()
        return lstat(path(url), &info) == 0 ? info : nil
    }

    static func exists(_ url: URL) -> Bool { info(url) != nil }

    /// Follows links, because a folder can be reached through one.
    private static func identity(_ path: String) -> (dev_t, ino_t)? {
        var info = stat()
        return stat(path, &info) == 0 ? (info.st_dev, info.st_ino) : nil
    }

    private static func device(_ url: URL) -> dev_t? { info(url)?.st_dev }
    /// Where things put into a folder end up. A link can lead to another disk.
    private static func disk(of folder: URL) -> dev_t? { identity(path(folder))?.0 }

    private static func isSame(_ a: URL, _ b: URL) -> Bool {
        guard let a = identity(path(a)), let b = identity(path(b)) else { return false }
        return a == b
    }

    /// Compares real files on the way up, so links and upper or lower case cannot fool it.
    public static func isSameOrInside(_ url: URL, _ folder: URL) -> Bool {
        guard let wanted = info(folder), wanted.st_mode & S_IFMT == S_IFDIR else { return false }
        var current = DirectoryReader.canonicalPath(url)
        while true {
            if let found = identity(current), found == (wanted.st_dev, wanted.st_ino) { return true }
            if current == "/" || current.isEmpty { return false }
            current = (current as NSString).deletingLastPathComponent
        }
    }

    private static func isPlainFolder(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
    }

    private static func differsOnlyInCase(_ a: URL, _ b: URL) -> Bool {
        guard a.lastPathComponent != b.lastPathComponent,
              a.lastPathComponent.compare(b.lastPathComponent, options: .caseInsensitive) == .orderedSame,
              isSame(a.deletingLastPathComponent(), b.deletingLastPathComponent()),
              let first = info(a), let second = info(b)
        else { return false }
        return first.st_dev == second.st_dev && first.st_ino == second.st_ino
    }

    /// Turns a system code into an error whose text the Mac can translate.
    private static func error(_ code: Int32, _ url: URL) -> any Error {
        let known: CocoaError.Code? = switch code {
        case EEXIST, ENOTEMPTY: .fileWriteFileExists
        case ENOENT: .fileNoSuchFile
        case EACCES, EPERM: .fileWriteNoPermission
        case ENOSPC, EDQUOT: .fileWriteOutOfSpace
        case EROFS: .fileWriteVolumeReadOnly
        case ENAMETOOLONG: .fileWriteInvalidFileName
        default: nil
        }
        if let known { return CocoaError(known, userInfo: [NSFilePathErrorKey: path(url), NSURLErrorKey: url]) }
        return NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: path(url)])
    }

    // MARK: Collecting results

    private func collect(_ url: URL, _ work: (inout Outcome) throws -> Void) -> Outcome {
        var outcome = Outcome()
        do { try work(&outcome) } catch { outcome.failures.append(Failure(url: url, error: error)) }
        return outcome
    }

    /// One failed item does not stop the others.
    private func each(
        _ urls: [URL], _ cancellation: Cancellation, _ progress: (Int, URL) -> Void = { _, _ in },
        _ work: (URL, inout Outcome) throws -> Void
    ) -> Outcome {
        var outcome = Outcome()
        for (index, url) in urls.enumerated() {
            if cancellation.waitOrStop() { outcome.wasCancelled = true; break }
            progress(index, url)
            do {
                try work(url, &outcome)
            } catch is CancellationError {
                outcome.wasCancelled = true
                break
            } catch {
                outcome.failures.append(Failure(url: url, error: error))
            }
        }
        return outcome
    }
}

private extension String {
    /// Cut to fit the length limit of file names.
    func prefixed(toBytes limit: Int) -> String {
        var text = self
        while text.utf8.count > limit { text.removeLast() }
        return text
    }
}
