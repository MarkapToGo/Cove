import Foundation
import UniformTypeIdentifiers

/// The text in a file, together with everything needed to write it back the way it was.
public struct TextFile: Sendable, Equatable {
    /// The first bytes of a file, or nil if it can't be read. Blocking.
    public static func start(_ url: URL, _ count: Int) -> Data? {
        guard let stream = InputStream(url: url) else { return nil }
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: count)
        let read = stream.read(&bytes, maxLength: count)
        return read > 0 ? Data(bytes.prefix(read)) : nil
    }

    /// Tells whether a file is still the one that was read.
    public struct Stamp: Sendable, Equatable {
        let seconds: Int, nanoseconds: Int, size: Int64
        public init?(_ url: URL) {
            var info = stat()
            guard stat(url.path(percentEncoded: false), &info) == 0 else { return nil }
            (seconds, nanoseconds, size) = (info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec, Int64(info.st_size))
        }
    }

    public enum Problem: Error { case tooLarge, notText }

    /// Larger files are slow in any editor window.
    public static let largest = 10_000_000

    public var text: String
    public private(set) var encoding: String.Encoding
    private var mark: Data
    /// Lines ended with CR LF, as on Windows. In `text` they always end with LF.
    public private(set) var hasWindowsLines = false

    public init(text: String) { self.text = text; encoding = .utf8; mark = Data() }

    /// Fails for anything that would not come out exactly the same when written back.
    public init(_ data: Data) throws {
        guard data.count <= Self.largest else { throw Problem.tooLarge }
        let marks: [(Data, String.Encoding)] = [(Data([0xEF, 0xBB, 0xBF]), .utf8), (Data([0xFF, 0xFE]), .utf16LittleEndian), (Data([0xFE, 0xFF]), .utf16BigEndian)]
        let found = marks.first { data.starts(with: $0.0) }
        mark = found?.0 ?? Data()
        let body = Data(data.dropFirst(mark.count))
        if found == nil, body.contains(0) { throw Problem.notText }
        var decoded: (String, String.Encoding)?
        for candidate in found.map({ [$0.1] }) ?? [.utf8, .windowsCP1252, .isoLatin1] {
            if let text = String(data: body, encoding: candidate), text.data(using: candidate) == body { decoded = (text, candidate); break }
        }
        guard var (text, encoding) = decoded else { throw Problem.notText }
        // Mixed line ends stay exactly as they are.
        let bytes = Array(text.utf8), returns = bytes.count { $0 == 13 }
        if returns > 0 {
            var pairs = 0
            for index in bytes.indices.dropLast() where bytes[index] == 13 && bytes[index + 1] == 10 { pairs += 1 }
            if pairs == returns, pairs == bytes.count(where: { $0 == 10 }) {
                hasWindowsLines = true
                text = text.replacingOccurrences(of: "\r\n", with: "\n")
            }
        }
        self.text = text
        self.encoding = encoding
    }

    /// The bytes for the file. Signs the old encoding does not know turn the file into UTF-8.
    public mutating func data() -> Data {
        // Pasted text can have such line ends already.
        let full = hasWindowsLines ? text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n") : text
        if let body = full.data(using: encoding) { return mark + body }
        encoding = .utf8
        mark = Data()
        return Data(full.utf8)
    }

    // MARK: Which files

    public static func isMarkdown(_ url: URL) -> Bool { ["md", "markdown", "mdown", "mkd"].contains(url.pathExtension.lowercased()) }

    /// Text by type, but with a better home elsewhere: browser, table, picture, or Terminal.
    private static let elsewhere: Set<String> = ["html", "htm", "xhtml", "webarchive", "svg", "csv", "tsv", "rtf", "rtfd", "command", "tool", "webloc", "ics", "vcf", "eml"]

    /// Whether a double-click should open the file as text. Looks into files whose type says nothing. Blocking.
    public static func opensAsText(_ url: URL) -> Bool { !elsewhere.contains(url.pathExtension.lowercased()) && isText(url) }

    public static func isText(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true, (values.fileSize ?? 0) <= largest else { return false }
        let ending = url.pathExtension.lowercased(), type = UTType(filenameExtension: ending)
        if let type, type.conforms(to: .text), !["rtf", "rtfd"].contains(ending) { return true }
        // ".ts" is a video for macOS, though mostly TypeScript.
        guard ending.isEmpty || ending == "ts" || type == nil || type?.isDynamic == true else { return false }
        guard let stream = InputStream(url: url) else { return false }
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = stream.read(&bytes, maxLength: bytes.count)
        guard count >= 0 else { return false }
        let start = Data(bytes.prefix(count))
        if start.contains(0) { return false }
        // The last sign may be cut in half.
        return (0...3).contains { String(data: start.dropLast($0), encoding: .utf8) != nil }
    }
}
