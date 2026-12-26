import Foundation

/// One entry in a folder, as shown in the list.
public struct FileItem: Sendable, Equatable {
    public let url: URL
    /// The name to show, localized like Finder does ("Programme" for "Applications").
    public let name: String
    /// True for folders the user can step into. Packages such as apps count as files.
    public let isFolder: Bool
    public let isSymbolicLink: Bool
    public let isHidden: Bool
    /// Nil for folders and packages, whose size is not known without walking them.
    public let size: Int64?
    public let modified: Date?
    public let kind: String

    public init(
        url: URL, name: String, isFolder: Bool, isSymbolicLink: Bool = false,
        isHidden: Bool = false, size: Int64?, modified: Date?, kind: String
    ) {
        self.url = url
        self.name = name
        self.isFolder = isFolder
        self.isSymbolicLink = isSymbolicLink
        self.isHidden = isHidden
        self.size = size
        self.modified = modified
        self.kind = kind
    }
}
