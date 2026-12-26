import AppKit
import CoveCore

extension NSPasteboard {
    /// The clipboard for files. Tests name a private one, so they never touch the user's.
    static let forFiles = ProcessInfo.processInfo.environment["COVE_PASTEBOARD"].map { NSPasteboard(name: .init($0)) } ?? .general

    private static let onlyFiles: [ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]

    func write(paths urls: [URL]) {
        clearContents()
        setString(urls.map { $0.path(percentEncoded: false) }.map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }.joined(separator: "\n"), forType: .string)
    }

    var hasFiles: Bool { canReadObject(forClasses: [NSURL.self], options: Self.onlyFiles) }

    var files: [URL] {
        let urls = readObjects(forClasses: [NSURL.self], options: Self.onlyFiles) as? [URL] ?? []
        // Finder hands out references that follow a file around. Cove wants the plain path.
        return topLevel(urls.map { ($0 as NSURL).filePathURL ?? $0 })
    }

    func write(files urls: [URL]) {
        clearContents()
        writeObjects(urls as [NSURL])
        NotificationCenter.default.post(name: Self.cutChanged, object: nil)
    }

    // MARK: Cut

    static let cutChanged = Notification.Name("CoveCutChanged")
    private static let cutMark = NSPasteboard.PasteboardType("app.cove.cut")

    /// Like copying, with a note that the files should move. Nothing happens to them before they are pasted.
    /// Other apps don't know the note and paste a copy.
    func write(cut urls: [URL]) {
        clearContents()
        writeObjects(urls as [NSURL])
        addTypes([Self.cutMark], owner: nil)
        setString("1", forType: Self.cutMark)
        NotificationCenter.default.post(name: Self.cutChanged, object: nil)
    }

    var isCut: Bool { types?.contains(Self.cutMark) == true }
    var cutPaths: Set<String> { isCut ? Set(files.map(\.standardizedFileURL.path)) : [] }

    func clearFiles() {
        clearContents()
        NotificationCenter.default.post(name: Self.cutChanged, object: nil)
    }
}

/// Leaves out items inside a folder that is also in the list, since they go along with it.
func topLevel(_ urls: [URL]) -> [URL] {
    let paths = Set(urls.map(\.standardizedFileURL.path))
    return urls.filter { url in
        var parent = url.standardizedFileURL.deletingLastPathComponent()
        while parent.path != "/" {
            if paths.contains(parent.path) { return false }
            parent.deleteLastPathComponent()
        }
        return true
    }
}

/// Decides whether a drop copies or moves, by Finder's rules: move on the same disk, copy to another one,
/// Option always copies, Command always moves.
final class DropRules {
    private var sequence = -1
    private var urls: [URL] = []
    private var verdicts: [String: (allowed: Bool, sameFolder: Bool, sameDisk: Bool)] = [:]

    func operation(for info: any NSDraggingInfo, into folder: URL) -> NSDragOperation {
        if info.draggingSequenceNumber != sequence {
            sequence = info.draggingSequenceNumber
            urls = info.draggingPasteboard.files
            verdicts.removeAll()
        }
        guard !urls.isEmpty else { return [] }
        // This is asked again at every mouse movement, so look at the disk only once per folder.
        let verdict = verdicts[folder.path] ?? look(at: folder)
        verdicts[folder.path] = verdict
        guard verdict.allowed else { return [] }

        let mask = info.draggingSourceOperationMask
        if mask == .copy { return .copy }
        let canMove = !mask.isDisjoint(with: [.move, .generic])
        if !canMove { return mask.contains(.copy) ? .copy : [] }
        if verdict.sameFolder { return [] }
        if mask == .generic { return .move }
        return verdict.sameDisk || !mask.contains(.copy) ? .move : .copy
    }

    private func look(at folder: URL) -> (allowed: Bool, sameFolder: Bool, sameDisk: Bool) {
        func disk(_ url: URL) -> (any NSObjectProtocol)? {
            (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier
        }
        let target = disk(folder)
        return (
            allowed: !urls.contains { FileOperations.isSameOrInside(folder, $0) },
            sameFolder: urls.allSatisfy { $0.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path },
            sameDisk: target.map { target in urls.allSatisfy { disk($0)?.isEqual(target) == true } } ?? false
        )
    }
}
