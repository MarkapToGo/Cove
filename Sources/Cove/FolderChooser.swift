import AppKit
import CoveCore
import SwiftUI

/// Cove's own window for choosing folders, or an app. Looks like the browser, only smaller.
final class FolderChooser: ObservableObject {
    enum Kind { case folders, apps }

    struct Entry: Identifiable, Hashable {
        let url: URL, name: String
        var id: URL { url }
        static func == (a: Entry, b: Entry) -> Bool { a.url == b.url }
        func hash(into hasher: inout Hasher) { hasher.combine(url) }
    }

    let kind: Kind, title: String, button: String, allowsSeveral: Bool
    @Published private(set) var folder: URL
    @Published private(set) var entries: [Entry] = []
    @Published private(set) var problem: String?
    @Published var selection: Set<URL> = []
    @Published var filter = ""
    private var past: [URL] = []
    var onDone: (([URL]) -> Void)?

    init(_ kind: Kind, title: String, button: String, allowsSeveral: Bool = false, start: URL? = nil) {
        self.kind = kind
        self.title = title
        self.button = button
        self.allowsSeveral = allowsSeveral
        folder = start ?? (kind == .apps ? URL(filePath: "/Applications", directoryHint: .isDirectory) : .homeDirectory)
    }

    /// Empty if the user cancelled.
    static func choose(_ kind: Kind = .folders, title: String, button: String, allowsSeveral: Bool = false, over window: NSWindow) async -> [URL] {
        let chooser = FolderChooser(kind, title: title, button: button, allowsSeveral: allowsSeveral)
        let sheet = NSWindow(contentViewController: NSHostingController(rootView: FolderChooserView(chooser: chooser)))
        sheet.styleMask = [.titled]
        return await withCheckedContinuation { continuation in
            chooser.onDone = { [weak chooser] urls in
                chooser?.onDone = nil
                window.endSheet(sheet)
                continuation.resume(returning: urls)
            }
            window.beginSheet(sheet)
        }
    }

    // MARK: Places

    static var places: [Entry] {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        let iCloud = URL.homeDirectory.appending(path: "Library/Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory)
        var seen = Set<String>()
        return (Settings.favorites + [.homeDirectory, iCloud] + volumes).filter { FileManager.default.fileExists(atPath: $0.path) && seen.insert($0.path).inserted }
            .map { Entry(url: $0, name: $0 == iCloud ? "iCloud Drive" : FileManager.default.displayName(atPath: $0.path)) }
    }

    // MARK: Going around

    var shown: [Entry] {
        let matches = NameMatch.filter(filter)
        return filter.isEmpty ? entries : entries.filter { matches($0.name) }
    }
    var canGoBack: Bool { !past.isEmpty }
    var parent: URL? { folder.path == "/" ? nil : folder.deletingLastPathComponent() }

    /// What the button would take: the selected items, or the folder that is open.
    var choice: [URL] { selection.isEmpty ? (kind == .folders ? [folder] : []) : shown.map(\.url).filter(selection.contains) }

    func load() async {
        let url = folder, kind = kind
        let result = await Background.run { Result { ListOrder().sorted(try DirectoryReader.read(url, includeHidden: false)) } }
        guard url == folder else { return }
        switch result {
        case .success(let items):
            entries = items.filter { $0.isFolder || kind == .apps && $0.url.pathExtension == "app" }.map { Entry(url: $0.url, name: $0.name) }
            problem = nil
        case .failure(let error):
            entries = []
            problem = error.localizedDescription
        }
        selection.formIntersection(entries.map(\.url))
    }

    func go(to url: URL, remembering: Bool = true) {
        guard url != folder else { return }
        if remembering { past.append(folder) }
        folder = url
        filter = ""
        selection = []
        Task { await load() }
    }

    func goBack() { if let last = past.popLast() { go(to: last, remembering: false) } }

    /// A double-click steps into a folder, or takes an app.
    func open(_ urls: Set<URL>) {
        guard let url = urls.first else { return }
        if url.pathExtension == "app" { onDone?([url]) } else { go(to: url) }
    }

    func newFolder(window: NSWindow?) async {
        guard let made = await FileChanges.shared.createFolder(in: folder, window: window).first else { return }
        filter = ""
        await load()
        // Inside a linked folder, the list names things by their real place.
        selection = Set(entries.map(\.url).filter { $0.lastPathComponent == made.lastPathComponent })
    }
}

struct FolderChooserView: View {
    @ObservedObject var chooser: FolderChooser

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(chooser.title).font(.headline)
                Spacer()
                TextField(text("Filter"), text: $chooser.filter).textFieldStyle(.roundedBorder).frame(width: 160)
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
            Divider()
            HStack(spacing: 0) {
                places.frame(width: 170)
                Divider()
                VStack(spacing: 0) {
                    path
                    Divider()
                    files
                }
            }
            Divider()
            HStack(spacing: 10) {
                if chooser.kind == .folders { Button(text("New Folder")) { Task { await chooser.newFolder(window: NSApp.keyWindow) } } }
                Spacer()
                Button(text("Cancel")) { chooser.onDone?([]) }.keyboardShortcut(.cancelAction)
                Button(chooser.button) { chooser.onDone?(chooser.choice) }.keyboardShortcut(.defaultAction).disabled(chooser.choice.isEmpty)
            }
            .padding(14)
        }
        .frame(width: 640, height: 440)
        .task { await chooser.load() }
    }

    private var places: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(FolderChooser.places) { place in
                    Button { chooser.go(to: place.url) } label: {
                        HStack(spacing: 7) {
                            icon(place.url)
                            Text(place.name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(chooser.folder.path == place.url.path ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 7))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(8)
        }
    }

    private var path: some View {
        HStack(spacing: 8) {
            Button { chooser.goBack() } label: { Image(systemName: "chevron.left") }.disabled(!chooser.canGoBack).help(text("Back")).accessibilityLabel(text("Back"))
            Button { if let parent = chooser.parent { chooser.go(to: parent) } } label: { Image(systemName: "chevron.up") }
                .disabled(chooser.parent == nil).help(text("Enclosing Folder")).accessibilityLabel(text("Enclosing Folder"))
            icon(chooser.folder)
            Text(FileManager.default.displayName(atPath: chooser.folder.path)).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            Spacer()
        }
        .buttonStyle(.borderless).padding(.horizontal, 12).padding(.vertical, 8)
    }

    @ViewBuilder private var files: some View {
        if chooser.shown.isEmpty {
            Text(chooser.problem ?? text(chooser.filter.isEmpty ? "No folders in here" : "Nothing found"))
                .foregroundStyle(.secondary).multilineTextAlignment(.center).padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if chooser.allowsSeveral {
            List(chooser.shown, selection: $chooser.selection) { row($0) }.modifier(Opening(chooser: chooser))
        } else {
            List(chooser.shown, selection: Binding(get: { chooser.selection.first }, set: { chooser.selection = $0.map { [$0] } ?? [] })) { row($0) }.modifier(Opening(chooser: chooser))
        }
    }

    private struct Opening: ViewModifier {
        let chooser: FolderChooser
        func body(content: Content) -> some View {
            content.scrollContentBackground(.hidden).alternatingRowBackgrounds()
                .contextMenu(forSelectionType: URL.self) { _ in } primaryAction: { chooser.open($0) }
        }
    }

    private func row(_ entry: FolderChooser.Entry) -> some View {
        HStack(spacing: 7) {
            icon(entry.url)
            Text(entry.name).lineLimit(1).truncationMode(.middle)
        }
    }

    private func icon(_ url: URL) -> some View { Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().interpolation(.high).frame(width: 18, height: 18) }
}
