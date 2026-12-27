import Foundation
import UniformTypeIdentifiers

/// Reads folder contents. Blocking: call it off the main thread.
public enum DirectoryReader {
    private static let keys: Set<URLResourceKey> = [
        .hasHiddenExtensionKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey,
        .fileSizeKey, .contentModificationDateKey, .contentTypeKey,
    ]

    public static func read(_ folder: URL, includeHidden: Bool = false) throws -> [FileItem] {
        // Asking the system to describe a type is slow, and most folders hold only a few types.
        var kinds: [String: String] = [:]
        guard let system = systemCounterpart(of: folder) else {
            return try BulkReader.read(folder, includeHidden: includeHidden, &kinds) ?? readOneByOne(folder, includeHidden: includeHidden)
        }
        let items = try readOneByOne(folder, includeHidden: includeHidden)
        let present = Set(items.map(\.url.lastPathComponent))
        return items + ((try? readOneByOne(system, includeHidden: includeHidden)) ?? []).filter { !present.contains($0.url.lastPathComponent) }
    }

    /// The thorough way, which works on every disk. It also gives the exact reason if a folder can't be read.
    static func readOneByOne(_ folder: URL, includeHidden: Bool) throws -> [FileItem] {
        var kinds: [String: String] = [:]
        return try list(folder, includeHidden).compactMap { item($0, &kinds) }
    }

    public static func item(at url: URL) -> FileItem? {
        var kinds: [String: String] = [:]
        return item(url, &kinds)
    }

    /// Nil if the file vanished between listing and reading.
    static func item(_ url: URL, _ kinds: inout [String: String]) -> FileItem? {
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        let isDirectory = values.isDirectory ?? false
        let isPackage = values.isPackage ?? false
        let type = values.contentType?.identifier
        let kind = type.flatMap { kinds[$0] } ?? describe(url)
        if let type { kinds[type] = kind }
        return FileItem(
            url: url,
            name: displayName(url, values),
            isFolder: isDirectory && !isPackage,
            isSymbolicLink: values.isSymbolicLink ?? false,
            isHidden: values.isHidden ?? false,
            size: isDirectory ? nil : values.fileSize.map(Int64.init),
            modified: values.contentModificationDate,
            kind: kind
        )
    }

    private static func list(_ folder: URL, _ includeHidden: Bool) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: behindLink(folder), includingPropertiesForKeys: Array(keys), options: includeHidden ? [] : [.skipsHiddenFiles]
        )
    }

    /// Apple's own apps live on the sealed system disk. Finder shows them together with yours, and so does Cove.
    static func systemCounterpart(of folder: URL) -> URL? {
        switch folder.standardizedFileURL.path {
        case "/Applications": URL(filePath: "/System/Applications", directoryHint: .isDirectory)
        case "/Applications/Utilities": URL(filePath: "/System/Applications/Utilities", directoryHint: .isDirectory)
        default: nil
        }
    }

    /// Only folders and apps have translated names, and asking for one is slow, so plain files skip it.
    private static func displayName(_ url: URL, _ values: URLResourceValues) -> String {
        if values.isDirectory == true || values.isSymbolicLink == true || values.hasHiddenExtension == true,
           let name = (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName {
            return name
        }
        // The Mac stores a slash in a name as a colon.
        return url.lastPathComponent.replacing(":", with: "/")
    }

    /// The name in the language of the user, for the few folders and apps that have one. Cheap for all others.
    static func translatedName(of folder: URL) -> String? {
        guard ["app", "localized"].contains(folder.pathExtension.lowercased()) || access(folder.appending(path: ".localized").path(percentEncoded: false), F_OK) == 0 else { return nil }
        return (try? folder.resourceValues(forKeys: [.localizedNameKey]))?.localizedName
    }

    static func describe(_ url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey, .isRegularFileKey])
        return (values?.isRegularFile == true ? KindName.of(url) : nil) ?? values?.localizedTypeDescription ?? ""
    }

    /// Where opening a folder, link or alias leads, or nil if it is not a folder.
    public static func folderTarget(of url: URL) -> URL? {
        var target = url
        if (try? url.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile == true {
            guard let resolved = try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting])
            else { return nil }
            target = resolved
        }
        guard let values = try? target.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
              values.isDirectory == true, values.isPackage != true
        else { return nil }
        return target
    }

    /// macOS refuses to list a folder that is a link itself, so this is the real one then.
    static func behindLink(_ folder: URL) -> URL {
        guard (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true else { return folder }
        return URL(filePath: canonicalPath(folder), directoryHint: .isDirectory)
    }

    /// The path with every link resolved, in the form the system reports changes in.
    public static func canonicalPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path(percentEncoded: false), nil) else {
            return url.standardizedFileURL.path(percentEncoded: false)
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
