import AppKit
import CoveCore
import SwiftUI

/// Downloads rclone, only when the user asks for it.
final class RcloneInstaller: ObservableObject {
    @Published private(set) var tool = Rclone.find()
    @Published private(set) var progress: Double?
    @Published private(set) var problem: String?
    private var work: Task<Void, Never>?
    static var size: String { RcloneDownload.size.formatted(.byteCount(style: .file)) }

    func start(then done: (() -> Void)? = nil) {
        guard progress == nil else { return }
        progress = 0
        problem = nil
        work = Task {
            do {
                tool = try await RcloneDownload.install { part in Task { @MainActor in if self.progress != nil { self.progress = part } } }
                NotificationCenter.default.post(name: CloudDrives.changed, object: nil)
                done?()
            } catch is RcloneDownload.Problem {
                problem = text("The download is damaged or not the real rclone, so it was not used.")
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
            progress = nil
        }
    }

    func cancel() { work?.cancel() }
}

/// A kind of cloud storage, and what has to be asked for it.
struct CloudService: Identifiable {
    struct Field: Identifiable {
        let id: String, title: String
        var example = "", isSecret = false, isOptional = false
    }

    let id: String, title: String, symbol: String
    /// rclone's name for it, with everything that needs no question.
    let type: String
    var values: [String: String] = [:]
    /// Empty if the service has a sign-in page.
    var fields: [Field] = []

    /// Where the service offers its own app for the Mac. Its folder then appears among the locations.
    var app: URL? {
        let page: String? = switch id {
        case "drive": "https://www.google.com/drive/download/"
        case "dropbox": "https://www.dropbox.com/install"
        case "onedrive": "https://www.microsoft.com/microsoft-365/onedrive/download"
        case "box": "https://www.box.com/resources/downloads"
        case "pcloud": "https://www.pcloud.com/download-free-online-cloud-file-storage.html"
        case "protondrive": "https://proton.me/drive/download"
        case "mega": "https://mega.io/desktop"
        case "nextcloud": "https://nextcloud.com/install/"
        default: nil
        }
        return page.flatMap(URL.init(string:))
    }

    /// Its logo, or a symbol for what is a technique rather than a brand.
    @MainActor func image(side: CGFloat) -> Image { Logo.image(id, side: side).map { Image(nsImage: $0) } ?? Image(systemName: symbol) }

    private static var user: Field { Field(id: "user", title: text("User name")) }
    private static var pass: Field { Field(id: "pass", title: text("Password"), isSecret: true) }

    static var all: [CloudService] {
        [
            .init(id: "drive", title: "Google Drive", symbol: "triangle", type: "drive", values: ["scope": "drive"]),
            .init(id: "dropbox", title: "Dropbox", symbol: Glyph.dropbox.rawValue, type: "dropbox"),
            .init(id: "onedrive", title: "OneDrive", symbol: "cloud", type: "onedrive"),
            .init(id: "box", title: "Box", symbol: "cube", type: "box"),
            .init(id: "pcloud", title: "pCloud", symbol: "cloud.circle", type: "pcloud"),
            .init(id: "protondrive", title: "Proton Drive", symbol: "lock.shield", type: "protondrive", fields: [
                .init(id: "username", title: text("User name")), .init(id: "password", title: text("Password"), isSecret: true),
                .init(id: "2fa", title: text("Two-factor code"), isOptional: true),
            ]),
            .init(id: "mega", title: "MEGA", symbol: "m.circle", type: "mega", fields: [.init(id: "user", title: text("Email")), pass]),
            .init(id: "nextcloud", title: "Nextcloud", symbol: "circle.hexagongrid", type: "webdav", values: ["vendor": "nextcloud"], fields: [
                .init(id: "url", title: text("Address"), example: "https://cloud.example.com/remote.php/dav/files/name"), user, pass,
            ]),
            .init(id: "webdav", title: "WebDAV", symbol: "globe", type: "webdav", values: ["vendor": "other"], fields: [
                .init(id: "url", title: text("Address"), example: "https://example.com/webdav"), user, pass,
            ]),
            .init(id: "sftp", title: "SFTP", symbol: "terminal", type: "sftp", fields: [
                .init(id: "host", title: text("Server"), example: "example.com"), user,
                .init(id: "port", title: text("Port"), example: "22", isOptional: true),
                .init(id: "pass", title: text("Password"), example: text("Empty: use your SSH key"), isSecret: true, isOptional: true),
            ]),
            .init(id: "s3", title: text("S3 storage"), symbol: "server.rack", type: "s3", values: ["provider": "Other"], fields: [
                .init(id: "endpoint", title: text("Address"), example: "s3.example.com"), .init(id: "region", title: text("Region"), isOptional: true),
                .init(id: "access_key_id", title: text("Access key")), .init(id: "secret_access_key", title: text("Secret key"), isSecret: true),
            ]),
        ]
    }
}

/// What was entered so far, and the work of setting the drive up.
final class CloudForm: ObservableObject {
    enum Source { case service(CloudService), existing(Rclone.Remote) }
    enum Step: Equatable { case ready, signingIn, working }

    @Published var source: Source?
    @Published var name = ""
    @Published var values: [String: String] = [:]
    @Published var isEncrypted = false {
        didSet {
            // The encrypted drive is a second one, so it needs a second name.
            guard case .existing(let remote) = source, isEncrypted != oldValue, name == remote.name || !isEncrypted else { return }
            name = isEncrypted ? text("%@ encrypted", remote.name) : remote.name
        }
    }
    @Published var folder = text("Encrypted")
    @Published var password = ""
    @Published var repeated = ""
    @Published var salt = ""
    @Published private(set) var remotes: [Rclone.Remote] = []
    @Published private(set) var step = Step.ready
    @Published var problem: String?

    @Published private(set) var rclone: Rclone?
    /// Looks again after the download.
    func findRclone() { rclone = CloudDrives.rclone; Task { await load() } }
    var onDone: ((CloudDrives.Drive?) -> Void)?
    private var setup: RcloneSetup?
    private var work: Task<Void, Never>?
    /// The storage below the encryption, set up but not finished. A second try goes on from here.
    /// Only for the same service with the same entries: otherwise the files would land in another account.
    private var pending: (name: String, service: String, entered: [String: String])?
    /// Names that are being set up right now. If that is cancelled, they have to go again.
    private var unfinished: [String] = []
    private var cleaning: Task<Void, Never>?
    private func dropPending() {
        guard let old = pending, let setup else { return }
        pending = nil
        // This rclone may still remember where the old name led. The next one starts afresh.
        self.setup = nil
        cleaning = Task { await setup.forget(old.name); setup.stop() }
    }
    private var entered: [String: String] { values.compactMapValues { $0.isEmpty ? nil : $0.trimmingCharacters(in: .newlines) } }
    /// Whether the storage of a try before can be used again.
    private var fitsPending: Bool { if case .service(let service) = source, isEncrypted, let pending { pending.service == service.id && pending.entered == entered } else { false } }

    init(_ rclone: Rclone? = CloudDrives.rclone) { self.rclone = rclone }

    func load() async {
        guard let rclone else { return }
        let found = await Background.run { (try? rclone.remotes()) ?? [] }, saved = CloudDrives.saved
        remotes = found.filter { remote in !saved.contains { $0.name == remote.name } }
    }

    func choose(_ source: Source) {
        self.source = source
        problem = nil
        values = [:]
        isEncrypted = false
        switch source {
        case .service(let service): name = service.title
        case .existing(let remote): name = remote.name
        }
    }

    /// What is still missing, or nil if it can start.
    var missing: String? {
        guard let source else { return "" }
        if case .service(let service) = source, service.fields.contains(where: { !$0.isOptional && values[$0.id, default: ""].isEmpty }) { return "" }
        if !Rclone.isValid(name: name) { return name.isEmpty ? "" : text("A name can have letters, numbers, spaces and . - _ + @") }
        guard isEncrypted else { return nil }
        if case .existing(let remote) = source, remote.name == name { return text("Give the encrypted drive a name of its own.") }
        if password.isEmpty || folder.isEmpty { return "" }
        return password == repeated ? nil : repeated.isEmpty ? "" : text("The two passwords are different.")
    }

    func start() {
        guard missing == nil, step == .ready, let source, let rclone else { return }
        problem = nil
        let signsIn = if case .service(let service) = source { service.fields.isEmpty && !fitsPending } else { false }
        step = signsIn ? .signingIn : .working
        work = Task {
            do {
                let drive = try await setUp(source, rclone)
                // Whoever cancelled gets no drive, even if the last request went through. Its settings are being forgotten.
                if !Task.isCancelled {
                    setup?.stop()
                    onDone?(drive)
                }
            } catch is RcloneSetup.EncryptionProblem {
                problem = text("There are already files in this folder, and the password does not fit them.")
            } catch {
                if !Task.isCancelled { problem = Self.readable(error) }
            }
            step = .ready
        }
    }

    private func setUp(_ source: Source, _ rclone: Rclone) async throws -> CloudDrives.Drive {
        if !fitsPending { dropPending() }
        await cleaning?.value
        if case .existing(let remote) = source, !isEncrypted { return .init(name: remote.name, isEncrypted: remote.isEncrypted, service: remote.isEncrypted ? "" : remote.type) }
        let setup: RcloneSetup
        if let running = self.setup { setup = running } else { setup = try await RcloneSetup(rclone); self.setup = setup }
        let taken = try await setup.names()
        guard !taken.contains(name) else { throw Rclone.Problem(text("There is already a drive named “%@”.", name)) }

        let base: String
        switch source {
        case .existing(let remote): base = remote.name
        case .service(let service):
            if let pending { base = pending.name } else {
                // With encryption, the storage itself stays in the background.
                base = isEncrypted ? "\(name)-\(service.type)" : name
                let entered = entered
                guard !taken.contains(base) else { throw Rclone.Problem(text("There is already a drive named “%@”.", base)) }
                unfinished.append(base)
                defer { unfinished.removeAll { $0 == base } }
                try await setup.add(base, type: service.type, service.values.merging(entered) { $1 })
                do { _ = try await setup.count(base + ":") } catch { await setup.forget(base); throw error }
                if isEncrypted { pending = (base, service.id, entered) }
            }
        }
        step = .working
        // Nextcloud is WebDAV to rclone, but has a logo of its own.
        let service = if case .service(let service) = source { service.id } else { "" }
        guard isEncrypted else { return .init(name: name, isEncrypted: false, service: service) }
        unfinished.append(name)
        defer { unfinished.removeAll { $0 == name } }
        try await setup.addEncrypted(name, in: base, folder: folder, password: password, salt: salt)
        pending = nil
        return .init(name: name, isEncrypted: true)
    }

    /// Stops a sign-in that is still waiting, and takes back what is only half set up.
    func cancel() {
        work?.cancel()
        let setup = setup, names = unfinished + [pending?.name].compactMap(\.self), rclone = rclone
        self.setup = nil
        Task {
            await cleaning?.value
            setup?.stop()
            // Only now, and with a new rclone: a request that was cancelled can still have been carried out by the old one.
            guard !names.isEmpty, let rclone, let last = try? await RcloneSetup(rclone) else { return }
            for name in names { await last.forget(name) }
            last.stop()
        }
        onDone?(nil)
    }

    /// rclone puts the reason at the end of a long line.
    static func readable(_ error: any Error) -> String {
        let whole = error.localizedDescription
        return whole.count > 300 ? "… " + whole.suffix(300) : whole
    }
}

/// Beside something that works but has not been tried much yet.
struct BetaMark: View {
    var body: some View {
        Text(text("Beta")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 7).padding(.vertical, 2).background(.quaternary, in: .capsule)
    }
}

struct CloudSheet: View {
    @ObservedObject var form: CloudForm
    @StateObject private var installer = RcloneInstaller()
    @AppStorage(Settings.cloudInBackground) private var inBackground = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if case .service(let service) = form.source { service.image(side: 24).frame(width: 24, height: 24) }
                Text(title).font(.headline)
                BetaMark()
            }
            .padding([.horizontal, .top], 20)
            Text(text("Not tested much yet. Keep a copy of important files elsewhere."))
                .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.top, 6)
            if form.source == nil { services } else if form.rclone == nil { needsRclone } else { details }
            Divider()
            HStack {
                if form.step != .ready {
                    ProgressView().controlSize(.small)
                    Text(form.step == .signingIn ? text("Sign in in your browser, then come back here.") : text("Setting up …")).foregroundStyle(.secondary)
                } else if form.rclone != nil, let note = form.problem ?? form.missing, !note.isEmpty {
                    Text(note).foregroundStyle(form.problem == nil ? Color.secondary : .red).font(.callout).textSelection(.enabled).lineLimit(4)
                }
                Spacer()
                if form.source != nil, form.step == .ready { Button(text("Back")) { installer.cancel(); form.source = nil; form.problem = nil } }
                Button(text("Cancel"), role: .cancel) { installer.cancel(); form.cancel() }.keyboardShortcut(.cancelAction)
                if form.source != nil, form.rclone == nil {
                    Button(text("Download rclone")) { installer.start { form.findRclone() } }.keyboardShortcut(.defaultAction).disabled(installer.progress != nil)
                } else if form.source != nil {
                    Button(text("Connect with rclone")) { form.start() }.keyboardShortcut(.defaultAction).disabled(form.missing != nil || form.step != .ready)
                }
            }
            .padding(16)
        }
        .frame(width: 540, height: 580)
        .task { await form.load() }
    }

    private var title: String {
        switch form.source {
        case nil: text("Connect Cloud Storage")
        case .service(let service): service.title
        case .existing(let remote): remote.name
        }
    }

    private var needsRclone: some View {
        Form {
            Section {
                LabeledContent {
                    if let progress = installer.progress { ProgressView(value: progress).frame(width: 140) } else { Text(RcloneInstaller.size) }
                } label: {
                    Text(verbatim: "rclone \(RcloneDownload.version)")
                    Text(verbatim: "downloads.rclone.org")
                }
                if let problem = installer.problem { Text(problem).foregroundStyle(.red).font(.callout) }
                background
            } header: {
                Text(text("Cove connects cloud storage with rclone, a free tool. It has to be downloaded once."))
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(text("Cove checks that it is the real one before using it, and keeps it in its own folder. Nothing else on your Mac is changed.")).foregroundStyle(.secondary)
                    Link(text("About rclone"), destination: URL(string: "https://rclone.org")!)
                }
            }
            otherWay
        }
        .formStyle(.grouped)
    }

    private var background: some View {
        Toggle(isOn: $inBackground) {
            Text(text("Keep cloud drives connected in the background"))
            Text(text("rclone connects them when Cove opens and keeps running after you quit. Otherwise they are disconnected when you quit."))
        }
    }

    /// The service's own app does the same without rclone.
    @ViewBuilder private var otherWay: some View {
        if case .service(let service) = form.source, let app = service.app {
            Section(text("Or without rclone")) {
                LabeledContent {
                    Link(text("Get the App"), destination: app)
                } label: {
                    Text(text("The %@ app", service.title))
                    Text(text("Install it and sign in there. %@ then appears under Locations by itself.", service.title))
                }
            }
        }
    }

    private var services: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(CloudService.all) { service in tile(service.title, service.image(side: 20)) { form.choose(.service(service)) } }
            }
            .padding(20)
            if !form.remotes.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(text("Already set up in rclone")).font(.subheadline).foregroundStyle(.secondary)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                        ForEach(form.remotes, id: \.name) { remote in tile(remote.name, picture(of: remote)) { form.choose(.existing(remote)) } }
                    }
                }
                .padding([.horizontal, .bottom], 20)
            }
        }
    }

    private func picture(of remote: Rclone.Remote) -> Image {
        CloudService.all.first { $0.type == remote.type && $0.type != "webdav" }?.image(side: 20) ?? Image(systemName: remote.isEncrypted ? "lock.icloud" : "cloud")
    }

    private func tile(_ title: String, _ picture: Image, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                picture.frame(width: 20)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
        }
        .controlSize(.large)
    }

    private func value(_ key: String) -> Binding<String> { Binding { form.values[key, default: ""] } set: { form.values[key] = $0 } }

    private var canEncrypt: Bool { if case .existing(let remote) = form.source { !remote.isEncrypted } else { true } }

    private var details: some View {
        Form {
            Section {
                Text(text("Connects through rclone. Your files stay in the cloud and are loaded when you open them.")).foregroundStyle(.secondary)
                TextField(text("Name in the sidebar"), text: $form.name).disabled(isFixedName)
                if case .service(let service) = form.source {
                    ForEach(service.fields) { field in
                        if field.isSecret {
                            SecureField(field.title, text: value(field.id), prompt: Text(field.example))
                        } else {
                            TextField(field.title, text: value(field.id), prompt: Text(field.isOptional && field.example.isEmpty ? text("Optional") : field.example))
                        }
                    }
                }
            } footer: {
                if case .service(let service) = form.source, service.fields.isEmpty { Text(text("Your browser opens so you can sign in. Cove never sees your password.")).foregroundStyle(.secondary) }
            }
            if canEncrypt {
                Section {
                    Toggle(isOn: $form.isEncrypted) {
                        Text(text("Encrypt files and names"))
                        Text(text("The service only stores unreadable data. You see your files as usual."))
                    }
                    if form.isEncrypted {
                        TextField(text("Folder for the encrypted files"), text: $form.folder)
                        SecureField(text("Password"), text: $form.password)
                        SecureField(text("Repeat password"), text: $form.repeated)
                        SecureField(text("Second password"), text: $form.salt, prompt: Text(text("Only if you already used one in rclone")))
                    }
                } footer: {
                    if form.isEncrypted { Text(text("Keep this password somewhere safe. Without it, nobody can read these files again, not even you. To open the drive without asking, this Mac remembers it in rclone’s settings file.")).foregroundStyle(.secondary) }
                }
            }
            Section { background }
            otherWay
        }
        .formStyle(.grouped)
        .disabled(form.step != .ready)
    }

    private var isFixedName: Bool { if case .existing = form.source { !form.isEncrypted } else { false } }
}
