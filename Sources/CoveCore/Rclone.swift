import Foundation

/// Cloud drives through rclone, a well-known tool for cloud storage that the user installs separately.
/// Every drive is one rclone process of its own. It keeps running without Cove and ends when the drive is disconnected.
/// Blocking: call it off the main thread.
public struct Rclone: Sendable {
    public struct Remote: Sendable, Equatable, Decodable {
        public let name: String
        public let type: String
        public var isEncrypted: Bool { type == "crypt" }
        public init(name: String, type: String) { self.name = name; self.type = type }
    }

    public struct Problem: LocalizedError, Equatable {
        public let errorDescription: String?
        public init(_ text: String) { errorDescription = text }
    }

    public let tool: URL
    /// Another setup file than rclone's own. For tests.
    public let config: URL?
    /// Where the drives appear, each in a folder with its name.
    public let drives: URL
    private let cache: URL

    public static let standardDrives = URL.applicationSupportDirectory.appending(path: "Cove/Drives", directoryHint: .isDirectory)

    public init(tool: URL, config: URL? = nil, drives: URL = standardDrives, cache: URL = .cachesDirectory.appending(path: "Cove/rclone", directoryHint: .isDirectory)) {
        self.tool = tool
        self.config = config
        self.drives = drives
        self.cache = cache
    }

    /// The user's own installation comes first, then the one Cove downloaded.
    /// Apps don't see the search path of the Terminal, so look in the usual places.
    public static func find() -> URL? {
        ["/opt/homebrew/bin/rclone", "/usr/local/bin/rclone", "/opt/local/bin/rclone", NSHomeDirectory() + "/bin/rclone", NSHomeDirectory() + "/.local/bin/rclone"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(filePath: $0) } ?? RcloneDownload.installed()
    }

    private var setup: [String] { config.map { ["--config", $0.path] } ?? [] }

    /// Names that work as a drive, a folder and an rclone remote.
    public static func isValid(name: String) -> Bool {
        guard let first = name.first, first.isLetter || first.isNumber, name.last != " ", name.utf8.count <= 60 else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || "_-.+@ ".contains($0) }
    }

    public func remotes() throws -> [Remote] {
        let output = Pipe()
        let process = try FileOperations.rclone(tool, ["listremotes", "--json", "--ask-password=false"] + setup, output: output)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let found = try? JSONDecoder().decode([Remote].self, from: data) else {
            throw Problem("rclone could not read its settings.")
        }
        return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: Connecting

    public func folder(_ name: String) -> URL { drives.appending(path: name, directoryHint: .isDirectory) }
    private func log(_ name: String) -> URL { drives.deletingLastPathComponent().appending(path: "Logs/\(name).log") }

    public func isConnected(_ name: String) -> Bool { Self.mounted().contains(DirectoryReader.canonicalPath(drives) + "/" + name) }

    /// The paths of everything that is mounted. Asks the system's own list, so a stuck drive can't hold this up.
    public static func mounted() -> Set<String> {
        var table: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&table, MNT_NOWAIT)
        guard count > 0, let table else { return [] }
        defer { free(table) }
        return Set((0..<Int(count)).map { index in
            withUnsafePointer(to: &table[index].f_mntonname) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
        })
    }

    /// Makes the drive appear in its folder. Returns once it is there.
    public func connect(_ name: String, timeout: TimeInterval = 40) throws -> URL {
        let folder = folder(name), log = log(name)
        if isConnected(name) { return folder }
        try FileOperations.makeLockedPlace(folder)
        try FileOperations.makeFolder(log.deletingLastPathComponent())
        // The log grows from run to run. Only what is new belongs to this one.
        let known = (try? Data(contentsOf: log))?.count ?? 0
        let process = try FileOperations.rclone(tool, [
            "nfsmount", name + ":", folder.path, "--daemon", "--daemon-wait", "0", "--ask-password=false",
            // Files that are open or were just changed are kept on this Mac, so every app can work with them.
            "--vfs-cache-mode", "full", "--vfs-cache-max-size", "10G", "--vfs-cache-max-age", "24h", "--vfs-write-back", "2s",
            "--vfs-read-chunk-size", "16M", "--buffer-size", "32M", "--dir-cache-time", "10m", "--attr-timeout", "5s",
            "--log-file", log.path,
        ] + ["--cache-dir", cache.path] + setup)
        process.waitUntilExit()
        let end = Date(timeIntervalSinceNow: timeout)
        while process.terminationStatus == 0, Date.now < end {
            if isConnected(name) { return folder }
            if let reason = failure(log, after: known) { throw Problem(reason) }
            usleep(50_000)
        }
        throw Problem(failure(log, after: known) ?? "rclone did not answer in time.")
    }

    private func failure(_ log: URL, after known: Int) -> String? {
        guard let data = try? Data(contentsOf: log), data.count > known else { return nil }
        return Self.reason(in: String(decoding: data.dropFirst(known), as: UTF8.self))
    }

    /// The last serious message, without date and rank.
    static func reason(in log: String) -> String? {
        for rank in ["CRITICAL: ", "Fatal error: "] {
            if let line = log.split(separator: "\n").last(where: { $0.contains(rank) }), let start = line.range(of: rank) {
                return String(line[start.upperBound...])
            }
        }
        return nil
    }

    /// Whether files saved on any of Cove's cloud drives are still on their way. rclone keeps a note beside each file it holds.
    public var isUploading: Bool {
        guard let notes = FileManager.default.enumerator(at: cache.appending(path: "vfsMeta"), includingPropertiesForKeys: [.isRegularFileKey]) else { return false }
        for case let note as URL in notes where (try? note.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            guard let data = try? Data(contentsOf: note), let facts = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if facts["Dirty"] as? Bool == true { return true }
        }
        return false
    }

    /// What was not uploaded yet stays on this Mac and is uploaded the next time.
    public func disconnect(_ name: String) throws {
        guard isConnected(name) else { return }
        try FileOperations.eject(folder(name))
    }
}
