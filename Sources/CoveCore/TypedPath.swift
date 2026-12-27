import Foundation

/// Understands a path typed or pasted by hand.
public enum TypedPath {
    /// Accepts full paths, "~", paths inside the current folder, "..", quotes, file links and paths copied from Terminal.
    public static func url(_ typed: String, in folder: URL) -> URL? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        for quote in ["\"", "'"] where text.count > 1 && text.hasPrefix(quote) && text.hasSuffix(quote) {
            text = String(text.dropFirst().dropLast())
        }
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("file://") { return URL(string: text)?.standardizedFileURL }
        let plain = locate(text, in: folder)
        // Terminal writes spaces as "\ ".
        if text.contains("\\"), !FileManager.default.fileExists(atPath: plain.path) {
            return locate(text.replacing(#/\\(.)/#) { $0.output.1 }, in: folder)
        }
        return plain
    }

    private static func locate(_ text: String, in folder: URL) -> URL {
        let path = (text as NSString).expandingTildeInPath
        return (path.hasPrefix("/") ? URL(filePath: path) : folder.appending(path: path)).standardizedFileURL
    }

    /// Completes the last part of the path to a folder name, as far as it is clear. Nil if nothing fits.
    public static func completed(_ typed: String, in folder: URL) -> String? {
        let cut = typed.lastIndex(of: "/").map(typed.index(after:)) ?? typed.startIndex
        let start = String(typed[..<cut]), part = String(typed[cut...])
        guard !(start.isEmpty && part.hasPrefix("~")), let parent = start.isEmpty ? folder : url(start, in: folder) else { return nil }
        // macOS refuses to list a folder through a link.
        let found = ((try? FileManager.default.contentsOfDirectory(at: parent.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { DirectoryReader.folderTarget(of: $0) != nil }
            .map(\.lastPathComponent)
            .filter { $0.hasPrefix(".") == part.hasPrefix(".") && $0.range(of: part, options: [.anchored, .caseInsensitive]) != nil || part.isEmpty && !$0.hasPrefix(".") }
        guard let first = found.first else { return nil }
        if found.count == 1 { return start + first + "/" }
        let common = found.dropFirst().reduce(first) { $0.commonPrefix(with: $1, options: .caseInsensitive) }
        return common.count > part.count ? start + common : nil
    }
}
