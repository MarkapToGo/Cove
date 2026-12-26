import CryptoKit
import Foundation

/// Gets rclone from its makers and keeps it in Cove's own folder.
///
/// One known version is downloaded, and its fingerprint is part of Cove. A file that differs by a single bit is never started.
public enum RcloneDownload {
    public static let version = "1.76.1"
    /// In bytes, to tell the user before.
    public static let size: Int64 = 32_800_000
    public static let standardTools = URL.applicationSupportDirectory.appending(path: "Cove/Tools", directoryHint: .isDirectory)

    #if arch(arm64)
    private static let chip = "arm64", fingerprint = "f8a11796fca19cf93e8f2ea9975c63ce976b48975af3f3ccf734441479eac292"
    #else
    private static let chip = "amd64", fingerprint = "e87e6578a46f1f4fc6c47f06cc998b738c6ef4499ead8409f1a85fef63386213"
    #endif
    private static var name: String { "rclone-v\(version)-osx-\(chip)" }

    public struct Problem: Error { }

    /// The one Cove downloaded, the newest first.
    public static func installed(in tools: URL = standardTools) -> URL? {
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: tools.path)) ?? []
        return folders.filter { $0.hasPrefix("rclone-") }.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { tools.appending(path: "\($0)/rclone") }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Returns the tool, ready to be used. Reports how much has arrived, from 0 to 1.
    public static func install(in tools: URL = standardTools, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        let watcher = Watcher(progress)
        let (file, response) = try await URLSession.shared.download(from: URL(string: "https://downloads.rclone.org/v\(version)/\(name).zip")!, delegate: watcher)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        try Task.checkCancellation()
        return try unpack(file, in: tools)
    }

    static func unpack(_ archive: URL, in tools: URL) throws -> URL {
        let data = try Data(contentsOf: archive)
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == fingerprint else { throw Problem() }
        let work = try FileOperations.makeTemporaryFolder(), folder = tools.appending(path: "rclone-\(version)", directoryHint: .isDirectory)
        try FileOperations.unzip(archive, to: work)
        try FileOperations.makeFolder(folder)
        let tool = folder.appending(path: "rclone")
        // It may be there already, from a download at the same time.
        if !FileManager.default.isExecutableFile(atPath: tool.path) { try FileOperations.moveWithoutOverwriting(work.appending(path: "\(name)/rclone"), to: tool) }
        return tool
    }

    private final class Watcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let report: @Sendable (Double) -> Void
        private var observation: NSKeyValueObservation?
        init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            observation = task.progress.observe(\.fractionCompleted) { [report] progress, _ in report(progress.fractionCompleted) }
        }
    }
}
