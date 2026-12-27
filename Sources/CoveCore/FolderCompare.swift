import Foundation

/// Compares two folders with everything in them. Only reads. Blocking: call it off the main thread.
public struct FolderCompare: Sendable {
    public enum State: Sendable, CaseIterable {
        case onlyLeft, onlyRight, different
        /// At least one of them is only in the cloud. Files have the same size then.
        case unread
    }
    public struct Side: Equatable, Sendable { public let size: Int64, modified: Date }
    public struct Entry: Equatable, Sendable {
        /// Seen from the folders that are compared.
        public let path: String
        public let isFolder: Bool, state: State, left: Side?, right: Side?
    }

    public let left: URL, right: URL
    /// Everything that is not the same. A folder that is only on one side is one entry.
    public private(set) var entries: [Entry] = []
    public private(set) var same = 0
    /// Folders and files that could not be read.
    public private(set) var refused = 0

    private struct Known { let name: String; var info = stat(); var mode: mode_t { info.st_mode & S_IFMT } }

    /// Nil if cancelled. "progress" tells how many files were looked at, "isAway" what is only in the cloud.
    public init?(
        _ left: URL, _ right: URL, includeHidden: Bool, cancellation: FileOperations.Cancellation, isAway: (stat) -> Bool = { $0.st_flags & UInt32(SF_DATALESS) != 0 }, progress: (Int) -> Void = { _ in }
    ) {
        self.left = left
        self.right = right
        var pairs: [(path: String, left: Side, right: Side, size: Int64)] = [], open = [""]
        while let folder = open.popLast() {
            if cancellation.isCancelled { return nil }
            guard let a = Self.list(left.path(percentEncoded: false), folder, includeHidden), let b = Self.list(right.path(percentEncoded: false), folder, includeHidden) else { refused += 1; continue }
            for name in Set(a.keys).union(b.keys) {
                let path = folder.isEmpty ? name : folder + "/" + name
                switch (a[name], b[name]) {
                case (let one?, nil): entries.append(Entry(path: path, isFolder: one.mode == S_IFDIR, state: .onlyLeft, left: Self.side(one), right: nil))
                case (nil, let two?): entries.append(Entry(path: path, isFolder: two.mode == S_IFDIR, state: .onlyRight, left: nil, right: Self.side(two)))
                case (let one?, let two?):
                    if one.mode == S_IFDIR, two.mode == S_IFDIR {
                        // Listing a folder that is only in the cloud would download its contents.
                        if isAway(one.info) || isAway(two.info) { entries.append(Entry(path: path, isFolder: true, state: .unread, left: Self.side(one), right: Self.side(two))) } else { open.append(path) }
                        continue
                    }
                    let state: State?
                    if one.mode != two.mode { state = .different }
                    else if one.mode == S_IFLNK { state = Self.goal(left, folder, one.name) == Self.goal(right, folder, two.name) ? nil : .different }
                    else if one.mode != S_IFREG || one.info.st_dev == two.info.st_dev && one.info.st_ino == two.info.st_ino { state = nil }
                    else if one.info.st_size != two.info.st_size { state = .different }
                    else if one.info.st_size == 0 { state = nil }
                    else if isAway(one.info) || isAway(two.info) { state = .unread }
                    else { pairs.append((path, Self.side(one), Self.side(two), one.info.st_size)); continue }
                    if let state { entries.append(Entry(path: path, isFolder: false, state: state, left: Self.side(one), right: Self.side(two))) } else { same += 1 }
                case (nil, nil): break
                }
            }
        }
        // The same size can still hide something else, so these are read. Several at once, which fast disks like.
        var done = 0
        for start in stride(from: 0, to: pairs.count, by: 32) {
            if cancellation.isCancelled { return nil }
            let part = pairs[start..<min(start + 32, pairs.count)].map { $0 }
            var results = [Bool?](repeating: nil, count: part.count)
            results.withUnsafeMutableBufferPointer { places in
                nonisolated(unsafe) let places = places
                DispatchQueue.concurrentPerform(iterations: part.count) { places[$0] = Self.isSame(left.appending(path: part[$0].path), right.appending(path: part[$0].path), cancellation) }
            }
            for (pair, isSame) in zip(part, results) {
                switch isSame {
                case true?: same += 1
                case false?: entries.append(Entry(path: pair.path, isFolder: false, state: .different, left: pair.left, right: pair.right))
                case nil: refused += 1
                }
            }
            done += part.count
            progress(done)
        }
        if cancellation.isCancelled { return nil }
        entries.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    public func count(_ state: State) -> Int { entries.count { $0.state == state } }

    /// What to mark on one side, by path from there: the entries, and every folder with one inside.
    public func marks(onLeft: Bool) -> [String: State] {
        var result: [String: State] = [:]
        for entry in entries {
            var parent = (entry.path as NSString).deletingLastPathComponent
            while !parent.isEmpty, result[parent] == nil { result[parent] = .different; parent = (parent as NSString).deletingLastPathComponent }
            if entry.state != (onLeft ? .onlyRight : .onlyLeft) { result[entry.path] = entry.state }
        }
        return result
    }

    private static func side(_ known: Known) -> Side {
        Side(size: Int64(known.info.st_size), modified: Date(timeIntervalSince1970: Double(known.info.st_mtimespec.tv_sec) + Double(known.info.st_mtimespec.tv_nsec) / 1e9))
    }

    private static func goal(_ base: URL, _ folder: String, _ name: String) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: base.appending(path: folder).appending(path: name).path(percentEncoded: false))
    }

    /// By name. Two disks may write the same letters differently. Nil if the folder can't be read.
    private static func list(_ base: String, _ folder: String, _ includeHidden: Bool) -> [String: Known]? {
        let path = folder.isEmpty ? base : (base.hasSuffix("/") ? base : base + "/") + folder
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
        var result: [String: Known] = [:]
        for name in names where name != ".DS_Store" && (includeHidden || !name.hasPrefix(".")) {
            var known = Known(name: name)
            guard lstat(path + "/" + name, &known.info) == 0, includeHidden || known.info.st_flags & UInt32(UF_HIDDEN) == 0 else { continue }
            result[name.precomposedStringWithCanonicalMapping] = known
        }
        return result
    }

    /// Nil if one of them can't be read.
    private static func isSame(_ a: URL, _ b: URL, _ cancellation: FileOperations.Cancellation) -> Bool? {
        let one = open(a.path(percentEncoded: false), O_RDONLY | O_NOFOLLOW)
        guard one >= 0 else { return nil }
        defer { close(one) }
        let two = open(b.path(percentEncoded: false), O_RDONLY | O_NOFOLLOW)
        guard two >= 0 else { return nil }
        defer { close(two) }
        let size = 1 << 18, bufferA = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16), bufferB = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { bufferA.deallocate(); bufferB.deallocate() }
        func fill(_ file: Int32, _ buffer: UnsafeMutableRawPointer) -> Int? {
            var total = 0
            while total < size { let got = read(file, buffer + total, size - total); if got < 0 { return nil }; if got == 0 { break }; total += got }
            return total
        }
        while !cancellation.isCancelled {
            guard let gotA = fill(one, bufferA), let gotB = fill(two, bufferB) else { return nil }
            if gotA != gotB || memcmp(bufferA, bufferB, gotA) != 0 { return false }
            if gotA < size { return true }
        }
        return nil
    }
}
