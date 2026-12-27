import Foundation
import UniformTypeIdentifiers

/// What found files have to be like, apart from their name.
public struct SearchRules: Codable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable { case folder, text, document, picture, video, audio, archive, app }
    public enum Age: String, CaseIterable, Codable, Sendable { case today, week, month, year, older }
    public enum Size: String, CaseIterable, Codable, Sendable { case empty, small, over10MB, over100MB, over1GB, over10GB }

    public var kind: Kind?, age: Age?, size: Size?
    public init(kind: Kind? = nil, age: Age? = nil, size: Size? = nil) { (self.kind, self.age, self.size) = (kind, age, size) }
    public var isEmpty: Bool { self == SearchRules() }

    /// Whether an item fits. Folders have no size of their own, so rules about the size leave them out.
    public func fits(_ item: FileItem, now: Date = .now) -> Bool {
        if let size {
            guard !item.isFolder, !item.isSymbolicLink, let bytes = item.size else { return false }
            switch size {
            case .empty: guard bytes == 0 else { return false }
            case .small: guard bytes < 1_000_000 else { return false }
            case .over10MB: guard bytes > 10_000_000 else { return false }
            case .over100MB: guard bytes > 100_000_000 else { return false }
            case .over1GB: guard bytes > 1_000_000_000 else { return false }
            case .over10GB: guard bytes > 10_000_000_000 else { return false }
            }
        }
        if let age {
            guard let date = item.modified else { return false }
            let days = switch age { case .today: 0; case .week: 7; case .month: 30; case .year, .older: 365 }
            let start = age == .today ? Calendar.current.startOfDay(for: now) : now.addingTimeInterval(-Double(days) * 86_400)
            guard age == .older ? date < start : date >= start else { return false }
        }
        if let kind, Self.kind(of: item) != kind { return false }
        return true
    }

    /// What macOS does not know without a program for it.
    private static let others: [String: Kind] = {
        var all: [String: Kind] = [:]
        for (kind, endings) in [
            (Kind.video, "mkv webm avi wmv flv ogv vob m2ts"), (.audio, "ogg oga opus flac wma ape mka"), (.picture, "webp avif jxl dds tga svg xcf kra"),
            (.archive, "7z rar jar xz zst lz4 lzma tar tgz tbz txz iso mrpack mcpack litemod"), (.document, "odt ods odp epub mobi pages numbers key"),
        ] { for ending in endings.split(separator: " ") { all[String(ending)] = kind } }
        return all
    }()

    public static func kind(of item: FileItem) -> Kind? {
        let ending = item.url.pathExtension.lowercased()
        if ending == "app" { return .app }
        if item.isFolder { return .folder }
        if let known = others[ending] { return known }
        // macOS knows many settings files only as data.
        if CodeLanguage.of(item.url, firstLine: "") != nil || TreeText.isTree(item.url) { return .text }
        guard let type = UTType(filenameExtension: ending) else { return nil }
        if type.conforms(to: .image) { return .picture }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .archive) || type.conforms(to: .diskImage) { return .archive }
        if ["pages", "numbers", "key", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "odt", "ods", "odp", "rtf", "rtfd", "epub"].contains(ending) || type.conforms(to: .pdf) { return .document }
        return type.conforms(to: .text) ? .text : nil
    }
}

/// A search that was kept, to be looked at again with one click.
public struct SavedSearch: Codable, Equatable, Sendable, Identifiable {
    public var id: String, name: String, folder: String, words: String
    public var isDeep: Bool, isInside: Bool, rules: SearchRules
    public init(id: String = UUID().uuidString, name: String, folder: String, words: String, isDeep: Bool, isInside: Bool, rules: SearchRules) {
        (self.id, self.name, self.folder, self.words, self.isDeep, self.isInside, self.rules) = (id, name, folder, words, isDeep, isInside, rules)
    }
}
