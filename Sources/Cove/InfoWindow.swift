import AppKit
import CoveCore
import SwiftUI

/// What is known about one item, or the sum of several.
final class ItemInfo: ObservableObject {
    let urls: [URL]
    let items: [FileItem]
    @Published private(set) var facts: FileFacts?
    @Published private(set) var tags: [Tag] = []
    @Published private(set) var size: FolderSize?
    @Published private(set) var isGone = false
    @Published var newTag = ""
    private let stop = FileOperations.Cancellation()
    weak var window: NSWindow?

    init(_ items: [FileItem]) {
        self.items = items
        urls = items.map(\.url)
        refresh()
        measure()
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: FileChanges.didFinish, object: nil)
    }

    var single: FileItem? { items.count == 1 ? items[0] : nil }
    var isOnCloudDrive: Bool { urls.contains(where: CloudDrives.holds) }

    @objc func refresh() {
        guard let single else { return }
        facts = FileFacts(single.url)
        isGone = facts == nil
        tags = isOnCloudDrive ? [] : Tag.of(single.url)
    }

    /// Folders on cloud drives are left out, because asking for every file there takes long.
    private func measure() {
        guard !isOnCloudDrive || items.allSatisfy({ !$0.isFolder }) else { return }
        let urls = urls, stop = stop
        Task {
            size = await Background.run {
                urls.reduce(FolderSize?.some(FolderSize())) { sum, url in
                    guard var sum, let part = FolderSize.measure(url, cancellation: stop) else { return nil }
                    sum.bytes += part.bytes
                    sum.unreadable += part.unreadable
                    return sum
                }
            }
        }
    }

    func close() { stop.cancel(); NotificationCenter.default.removeObserver(self) }

    func set(_ attribute: FileOperations.Attribute) {
        guard let single else { return }
        Task { await FileChanges.shared.set(attribute, on: single.url, window: window); refresh() }
    }

    func toggle(_ tag: Tag) { set(.tags(tags.contains(tag) ? tags.filter { $0 != tag } : tags + [tag])) }

    func addTag() {
        let name = newTag.trimmingCharacters(in: .whitespacesAndNewlines)
        newTag = ""
        guard !name.isEmpty, !tags.contains(where: { $0.name == name }) else { return }
        set(.tags(tags + [Tag.standard.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame } ?? Tag(name, .none)]))
    }
}

/// Opens one small window per item, and brings it back if it is open already.
final class InfoWindows: NSObject, NSWindowDelegate {
    static let shared = InfoWindows()
    private var open: [(window: NSWindow, info: ItemInfo)] = []

    func show(_ items: [FileItem], beside other: NSWindow?) {
        guard !items.isEmpty else { return }
        if let known = open.first(where: { $0.info.urls == items.map(\.url) }) { known.window.makeKeyAndOrderFront(nil); return }
        let info = ItemInfo(items), window = NSPanel(contentViewController: NSHostingController(rootView: InfoView(info: info)))
        window.styleMask = [.titled, .closable, .utilityWindow]
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.title = info.single.map { text("Info: %@", $0.name) } ?? text("%lld items", Int64(items.count))
        window.delegate = self
        info.window = window
        if let last = open.last?.window { window.setFrameTopLeftPoint(NSPoint(x: last.frame.minX + 22, y: last.frame.maxY - 22)) }
        else if let other { window.setFrameTopLeftPoint(NSPoint(x: other.frame.midX - window.frame.width / 2, y: other.frame.maxY - 80)) } else { window.center() }
        open.append((window, info))
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        open.removeAll { entry in
            guard entry.window === notification.object as? NSWindow else { return false }
            entry.info.close()
            return true
        }
    }
}

struct InfoView: View {
    @ObservedObject var info: ItemInfo

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: info.single.map { NSWorkspace.shared.icon(forFile: $0.url.path) } ?? NSWorkspace.shared.icon(for: .folder)).resizable().interpolation(.high).frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(info.single?.name ?? text("%lld items", Int64(info.items.count))).font(.headline).textSelection(.enabled)
                        Text(info.isGone ? text("This item is no longer here.") : info.single?.kind ?? "").foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                line("Size", size)
                if let item = info.single, let facts = info.facts {
                    line("Where", item.url.deletingLastPathComponent().path(percentEncoded: false))
                    line("Created", date(facts.created))
                    line("Modified", date(facts.modified))
                    line("Last opened", date(facts.opened))
                }
            }
            if let item = info.single, let facts = info.facts {
                if !info.isOnCloudDrive { tags }
                Section(text("Permissions")) {
                    access(.owner, facts.owner == NSUserName() ? text("%@ (you)", facts.owner) : facts.owner, facts, item)
                    access(.group, text("Group %@", facts.group), facts, item)
                    access(.everyone, text("Everyone else"), facts, item)
                    Toggle(isOn: Binding(get: { facts.isLocked }, set: { info.set(.locked($0)) })) {
                        Text(text("Locked"))
                        Text(text("Cannot be changed, renamed or deleted by mistake."))
                    }
                    .disabled(!facts.isMine)
                }
                .disabled(info.isOnCloudDrive)
            }
        }
        .formStyle(.grouped)
        .frame(width: 370, height: info.single == nil ? 200 : 620)
    }

    private var size: String {
        guard let size = info.size else { return info.isOnCloudDrive ? "--" : text("Calculating …") }
        let bytes = size.bytes.formatted(.byteCount(style: .file)), exact = size.bytes.formatted()
        return (size.unreadable > 0 ? text("at least %@", bytes) : bytes) + (size.bytes >= 1000 ? " (" + text("%@ bytes", exact) + ")" : "")
    }

    private func date(_ date: Date?) -> String { date?.formatted(date: .long, time: .shortened) ?? "--" }

    private func line(_ title: String, _ value: String) -> some View {
        LabeledContent(text(title)) { Text(value).textSelection(.enabled).multilineTextAlignment(.trailing) }
    }

    private var tags: some View {
        Section(text("Tags")) {
            HStack(spacing: 9) {
                ForEach(Tag.standard, id: \.self) { tag in
                    Button { info.toggle(tag) } label: {
                        Circle().fill(Color(nsColor: tag.color.paint)).frame(width: 18, height: 18)
                            .overlay { if info.tags.contains(tag) { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white) } }
                    }
                    .buttonStyle(.plain).help(tag.name).accessibilityLabel(tag.name).accessibilityAddTraits(info.tags.contains(tag) ? .isSelected : [])
                }
            }
            ForEach(info.tags.filter { !Tag.standard.contains($0) }, id: \.self) { tag in
                LabeledContent {
                    Button(text("Remove")) { info.toggle(tag) }
                } label: { Label { Text(tag.name) } icon: { Image(systemName: "tag.fill").foregroundStyle(Color(nsColor: tag.color.paint)) } }
            }
            TextField(text("New tag"), text: $info.newTag, prompt: Text(text("Name"))).onSubmit { info.addTag() }
        }
    }

    private func access(_ who: FileFacts.Who, _ name: String, _ facts: FileFacts, _ item: FileItem) -> some View {
        Picker(name, selection: Binding(get: { facts.access(who) }, set: { info.set(.mode(FileFacts.mode(facts.mode, giving: $0, to: who, isFolder: item.isFolder))) })) {
            Text(text("Read and write")).tag(FileFacts.Access.readWrite)
            Text(text("Read only")).tag(FileFacts.Access.read)
            if facts.access(who) == .write { Text(text("Write only")).tag(FileFacts.Access.write) }
            Text(text("No access")).tag(FileFacts.Access.none)
        }
        .disabled(!facts.isMine)
    }
}
