import AppKit
import CoveCore
import SwiftUI

/// Remembers where things came from that Cove itself moved to the Trash. Works even if macOS keeps the Trash closed.
enum TrashNotes {
    private static let key = "TrashNotes"

    static func add(_ steps: [FileOperations.Step]) {
        let new = steps.compactMap { step in if case .trashed(let original, let trash) = step { (original, trash) } else { nil } }
        guard !new.isEmpty else { return }
        var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        for (original, trash) in new {
            guard let file = TrashNote.number(of: trash) else { continue }
            all[trash.path] = ["from": original.path, "date": Date(), "file": NSNumber(value: file)] as [String: Any]
        }
        if all.count > 3000 {
            func date(_ entry: Any) -> Date { (entry as? [String: Any])?["date"] as? Date ?? .distantPast }
            for (path, _) in all.sorted(by: { date($0.value) < date($1.value) }).prefix(all.count - 3000) { all[path] = nil }
        }
        UserDefaults.standard.set(all, forKey: key)
    }

    static var all: [String: TrashNote] {
        (UserDefaults.standard.dictionary(forKey: key) ?? [:]).compactMapValues { entry in
            guard let entry = entry as? [String: Any], let from = entry["from"] as? String, let date = entry["date"] as? Date, let file = entry["file"] as? NSNumber else { return nil }
            return TrashNote(original: URL(filePath: from), deleted: date, file: file.uint64Value)
        }
    }
}

final class TrashModel: ObservableObject {
    /// One line of the list, with something to sort by in every column.
    nonisolated struct Row: Identifiable {
        let item: TrashedItem
        var id: URL { item.url }
        var name: String { item.name }
        var place: String { item.original.map { ($0.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath } ?? "" }
        var date: Date { item.deleted ?? .distantPast }
        var size: Int64 { item.file?.size ?? -1 }
    }

    @Published private(set) var rows: [Row] = []
    @Published private(set) var isBlocked = false
    @Published private(set) var isLoaded = false
    @Published var selection = Set<URL>()
    @Published var order = [KeyPathComparator(\Row.date, order: .reverse)] { didSet { rows.sort(using: order) } }
    /// Tests bring their own.
    var folders: @Sendable () -> [TrashFolder] = { TrashFolder.all(disks: FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? []) }
    weak var window: NSWindow?
    private var isWatching = false

    func start() {
        if !isWatching {
            isWatching = true
            for name in [FileChanges.didFinish, NSApplication.didBecomeActiveNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(changed), name: name, object: nil)
            }
        }
        changed()
    }

    func stop() {
        isWatching = false
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func changed() { Task { await load() } }

    func load() async {
        let folders = folders, notes = TrashNotes.all
        let found = await Background.run { TrashFolder.read(folders(), notes: notes) }
        rows = found.items.map(Row.init).sorted(using: order)
        isBlocked = found.isBlocked
        isLoaded = true
        selection.formIntersection(rows.map(\.id))
    }

    func rows(_ ids: Set<URL>) -> [Row] { rows.filter { ids.contains($0.id) } }

    func putBack(_ rows: [Row]) async {
        let known = rows.compactMap { row in row.item.original.map { (trash: row.id, original: $0) } }
        if !known.isEmpty { await FileChanges.shared.putBack(known, window: window) }
    }

    /// Without a known place, or to another one. Asks about taken names like any other move.
    func putBackElsewhere(_ rows: [Row]) async {
        guard let window, let folder = await FolderChooser.choose(title: text("Put Back To…"), button: text("Put Back"), over: window).first else { return }
        _ = await FileChanges.shared.transfer(rows.map(\.id), to: folder, move: true, window: window)
    }
}

/// The Trash of every disk in one list, in place of the files.
final class TrashViewController: NSViewController, Cover {
    let model = TrashModel()
    var coverTitle: String { text("Trash") }
    var place: SidebarViewController.Kind { .trash }

    override func loadView() {
        let page = NSHostingView(rootView: TrashView(model: model))
        // The page fits the window, never the other way round.
        page.sizingOptions = []
        view = page
    }
    func goBack() -> Bool { false }
    func stop() { model.stop() }
}

struct TrashView: View {
    @ObservedObject var model: TrashModel

    var body: some View {
        VStack(spacing: 0) {
            if model.isBlocked { hint; Divider() }
            if model.rows.isEmpty { empty } else { table }
            Divider()
            HStack(spacing: 10) {
                Text(text(model.rows.count == 1 ? "1 item" : "%lld items", Int64(model.rows.count))).foregroundStyle(.secondary)
                Spacer()
                let chosen = model.rows(model.selection)
                Button(text("Put Back To…")) { Task { await model.putBackElsewhere(chosen) } }.disabled(chosen.isEmpty)
                Button(text("Put Back")) { Task { await model.putBack(chosen) } }.disabled(!chosen.contains { $0.item.original != nil })
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
    }

    private var hint: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock").foregroundStyle(.secondary)
            Text(text("macOS keeps the Trash closed. For now you see what you deleted with Cove. With Full Disk Access you see everything."))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(text("Open System Settings")) { Settings.openPrivacy(fullDiskAccess: true) }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var empty: some View {
        VStack(spacing: 8) {
            if model.isLoaded {
                Image(systemName: "trash").font(.system(size: 30, weight: .light))
                Text(text(model.isBlocked ? "Nothing deleted with Cove is in the Trash." : "The Trash is empty."))
            } else { ProgressView().controlSize(.small) }
        }
        .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var table: some View {
        Table(model.rows, selection: $model.selection, sortOrder: $model.order) {
            TableColumn(text("Name"), value: \.name) { row in
                HStack(spacing: 6) {
                    if let file = row.item.file {
                        Image(nsImage: IconStore.shared.icon(for: file) { _ in model.objectWillChange.send() }).resizable().frame(width: 16, height: 16)
                    }
                    Text(row.name).lineLimit(1).truncationMode(.middle)
                }
            }
            .width(min: 140, ideal: 240)
            TableColumn(text("Was in"), value: \.place) { row in
                Text(row.place.isEmpty ? text("Unknown") : row.place).lineLimit(1).truncationMode(.head).foregroundStyle(.secondary).help(row.place)
            }
            .width(min: 100, ideal: 220)
            TableColumn(text("Deleted"), value: \.date) { row in
                Text(row.item.deleted?.formatted(date: .abbreviated, time: .shortened) ?? "–").lineLimit(1).foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: 140)
            TableColumn(text("Size"), value: \.size) { row in
                Text(row.size < 0 ? "–" : row.size.formatted(.byteCount(style: .file))).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 60, ideal: 76)
            TableColumn("") { row in
                Button(text(row.item.original == nil ? "Put Back To…" : "Put Back")) {
                    Task { if row.item.original == nil { await model.putBackElsewhere([row]) } else { await model.putBack([row]) } }
                }
                .buttonStyle(.link)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 100, ideal: 120)
        }
        .contextMenu(forSelectionType: URL.self) { ids in
            let rows = model.rows(ids)
            if rows.contains(where: { $0.item.original != nil }) { Button(text("Put Back")) { Task { await model.putBack(rows) } } }
            if !rows.isEmpty { Button(text("Put Back To…")) { Task { await model.putBackElsewhere(rows) } } }
        }
    }
}
