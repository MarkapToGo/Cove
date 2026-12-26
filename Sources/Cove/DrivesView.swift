import AppKit
import SwiftUI

final class DrivesModel: ObservableObject {
    typealias Drive = SidebarViewController.PlaceInfo
    @Published private(set) var drives: [Drive] = []
    @Published private(set) var spaces: [URL: DiskSpace] = [:]
    var onOpen: ((Drive) -> Void)?
    var onEject: ((Drive) -> Void)?
    private var isWatching = false

    func start() {
        if !isWatching {
            isWatching = true
            let center = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
                center.addObserver(self, selector: #selector(changed), name: name, object: nil)
            }
            for name in [FileChanges.didFinish, NSApplication.didBecomeActiveNotification, CloudDrives.changed, .settingsChanged] {
                NotificationCenter.default.addObserver(self, selector: #selector(changed), name: name, object: nil)
            }
        }
        changed()
    }

    func stop() {
        isWatching = false
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func changed() { Task { await load() } }

    func load() async {
        let connecting = CloudDrives.shared.connecting
        drives = await Background.run { SidebarViewController.drives(connecting: connecting) }
        // A slow server must not hold up the page.
        let urls = drives.filter(\.isDisk).map(\.url)
        spaces = await Background.run { Dictionary(urls.compactMap { url in DiskSpace.of(url).map { (url, $0) } }, uniquingKeysWith: { first, _ in first }) }
    }
}

/// Every disk and cloud drive with its free space, in place of the files.
final class DrivesViewController: NSViewController, Cover {
    let model = DrivesModel()
    var coverTitle: String { text("Drives") }
    var place: SidebarViewController.Kind { .drives }

    override func loadView() {
        let page = NSHostingView(rootView: DrivesView(model: model))
        // The page fits the window, never the other way round.
        page.sizingOptions = []
        view = page
    }
    func goBack() -> Bool { false }
    func stop() { model.stop() }
}

struct DrivesView: View {
    @ObservedObject var model: DrivesModel

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 380), spacing: 14)], alignment: .leading, spacing: 14) {
                ForEach(model.drives, id: \.url) { drive in
                    DriveCard(drive: drive, space: model.spaces[drive.url], open: { model.onOpen?(drive) }, eject: { model.onEject?(drive) })
                }
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct DriveCard: View {
    final class Hover: ObservableObject { @Published var isOver = false }
    let drive: DrivesModel.Drive, space: DiskSpace?, open: () -> Void, eject: () -> Void
    @StateObject private var hover = Hover()

    private var isOff: Bool { drive.isCloudDrive && !drive.isPlace }
    private var line: String {
        if drive.isConnecting { return text("Connecting …") }
        if isOff { return text("Not connected") }
        return space?.summary ?? " "
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                Image(nsImage: Glyph.image(drive.symbol) ?? NSImage()).resizable().scaledToFit().frame(width: 32, height: 32).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 5) {
                    Text(drive.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        .padding(.trailing, canEject ? 20 : 0)
                    if let space {
                        GeometryReader { room in
                            Capsule().fill(.quaternary)
                            Capsule().fill(space.share > 0.9 ? Color.red : .accentColor).frame(width: max(5, room.size.width * space.share))
                        }
                        .frame(height: 5)
                    }
                    Text(line).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .opacity(isOff ? 0.6 : 1)
            .padding(14).frame(maxWidth: .infinity, minHeight: 74, alignment: .leading)
            .background(.quaternary.opacity(hover.isOver ? 0.9 : 0.45), in: .rect(cornerRadius: 10))
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if canEject {
                Button(action: eject) { Image(systemName: "eject.fill").font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 22, height: 22).contentShape(.rect) }
                    .buttonStyle(.plain).help(text(drive.isCloudDrive ? "Disconnect" : "Eject")).padding(8)
            }
        }
        .onHover { hover.isOver = $0 }
        .help(drive.isPlace ? drive.url.path : "")
    }

    private var canEject: Bool { drive.canEject || drive.isCloudDrive && !isOff }
}
