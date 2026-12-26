import AppKit
import NetFS
import Network
import SwiftUI

/// Finds Macs, file servers and storage boxes that share files in the local network.
final class NetworkSearch: ObservableObject {
    struct Computer: Identifiable, Equatable {
        let id: String
        var url: URL? { id.addingPercentEncoding(withAllowedCharacters: .alphanumerics).flatMap { URL(string: "smb://\($0)._smb._tcp.local") } }
    }

    @Published private(set) var computers: [Computer] = []
    @Published private(set) var isBlocked = false
    @Published var address = ""
    @Published private(set) var isConnecting = false
    @Published private(set) var problem: String?
    /// Where the keyboard goes.
    enum Field { case list, address }
    @Published var field: Field?
    var onDone: ((URL) -> Void)?
    /// Tests don't search the real network.
    var looksAround = true
    private var browser: NWBrowser?

    func start() {
        guard browser == nil, looksAround else { return }
        problem = nil
        let browser = NWBrowser(for: .bonjour(type: "_smb._tcp", domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let names = results.compactMap { if case .service(let name, _, _, _) = $0.endpoint { name } else { nil } }
            Task { @MainActor in self?.computers = Set(names).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map(Computer.init) }
        }
        browser.stateUpdateHandler = { [weak self] state in
            // macOS asks once whether an app may look around in the local network.
            let isBlocked = if case .waiting = state { true } else { false }
            Task { @MainActor in self?.isBlocked = isBlocked }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() { browser?.cancel(); browser = nil }

    /// "server/share" is enough. Everything else has to say how to connect.
    static func url(_ typed: String) -> URL? {
        let typed = typed.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty, let url = URL(string: typed.contains("://") ? typed : "smb://" + typed), let host = url.host(), !host.isEmpty,
              ["smb", "afp", "nfs", "http", "https", "ftp"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    /// macOS asks for name and password itself, and which of the shared folders to open.
    func connect(_ url: URL) {
        guard !isConnecting else { return }
        isConnecting = true
        problem = nil
        Task {
            let (code, folder) = await Background.run { () -> (Int32, String?) in
                var points: Unmanaged<CFArray>?
                let code = NetFSMountURLSync(url as CFURL, nil, nil, nil, nil, nil, &points)
                return (code, (points?.takeRetainedValue() as? [String])?.first)
            }
            isConnecting = false
            // 17: it is connected already. -128 and 89: the user cancelled.
            if let folder, code == 0 || code == EEXIST { onDone?(URL(filePath: folder, directoryHint: .isDirectory)) }
            else if code != -128, code != ECANCELED { problem = text("The server could not be reached.") }
        }
    }
}

/// The network in place of the files: every computer that shares something, and a field for any other address.
final class NetworkViewController: NSViewController, Cover {
    let search = NetworkSearch()
    var coverTitle: String { text("Network") }
    var place: SidebarViewController.Kind { .network }

    override func loadView() { view = NSHostingView(rootView: NetworkView(search: search)) }

    func focus(onAddress: Bool) {
        view.window?.makeFirstResponder(view)
        search.field = nil
        // The view has to be on screen first.
        Task { search.field = onAddress ? .address : .list }
    }

    func goBack() -> Bool { false }
    func stop() { search.stop() }
}

struct NetworkView: View {
    @ObservedObject var search: NetworkSearch
    @FocusState private var focus: NetworkSearch.Field?
    @StateObject private var choice = Choice()
    private final class Choice: ObservableObject { @Published var id: String? }

    var body: some View {
        VStack(spacing: 0) {
            if search.computers.isEmpty { nothing } else { list }
            Divider()
            HStack(spacing: 10) {
                TextField(text("Server address"), text: $search.address, prompt: Text(verbatim: "smb://server/share"))
                    .textFieldStyle(.roundedBorder).labelsHidden().frame(maxWidth: 320).focused($focus, equals: .address).onSubmit(connectTyped)
                Button(text("Connect"), action: connectTyped).disabled(NetworkSearch.url(search.address) == nil || search.isConnecting)
                if search.isConnecting { ProgressView().controlSize(.small) }
                if let problem = search.problem { Text(problem).foregroundStyle(.red).font(.callout) }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .onChange(of: search.field) { if let field = search.field { focus = field } }
    }

    private var list: some View {
        List(search.computers, selection: $choice.id) { computer in
            HStack(spacing: 8) {
                Image(systemName: "desktopcomputer").foregroundStyle(.tint).frame(width: 20)
                Text(computer.id)
                Spacer()
                Text(text("File server")).foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden).alternatingRowBackgrounds().focused($focus, equals: .list)
        // A double-click or Return connects.
        .contextMenu(forSelectionType: String.self) { ids in Button(text("Connect")) { connect(ids) } } primaryAction: { connect($0) }
    }

    private var nothing: some View {
        VStack(spacing: 10) {
            if search.isBlocked {
                Text(text("Cove may not look around in your network yet. You can allow it under Privacy & Security, Local Network."))
            } else {
                ProgressView().controlSize(.small)
                Text(text("Looking for computers that share files …"))
            }
        }
        .foregroundStyle(.secondary).multilineTextAlignment(.center).padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func connect(_ ids: Set<String>) { if let url = search.computers.first(where: { ids.contains($0.id) })?.url { search.connect(url) } }
    private func connectTyped() { if let url = NetworkSearch.url(search.address) { search.connect(url) } }
}
