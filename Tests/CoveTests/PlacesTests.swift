import SwiftUI
import AppKit
import AVFoundation
@testable import Cove
@testable import CoveCore
import Testing

/// A made-up photo library: colored pictures over several months.
@MainActor private final class PretendPhotos: PhotoSource {
    var onChange: (() -> Void)?
    var isAllowed = true
    /// Copies wait until this is over.
    var delay = Duration.zero
    let all: [Photo]
    init(_ count: Int) {
        all = (0..<count).map { Photo(id: "p\($0)", date: Date(timeIntervalSince1970: 1_790_000_000 - Double($0) * 86_400 * 3), seconds: $0 % 7 == 3 ? 75 : 0, isVideo: $0 % 7 == 3, isFavorite: $0 % 5 == 0) }
    }
    func allow() async -> Bool { isAllowed }
    func albums() async -> [Album] { [Album(id: "all", title: "Alle", kind: .all), Album(id: "f", title: "Favoriten", kind: .favorites), Album(id: "x", title: "Urlaub")] }
    func photos(in album: Album) async -> [Photo] { album.kind == .favorites ? all.filter(\.isFavorite) : album.kind == .all ? all : [] }
    func picture(of photo: Photo, side: CGFloat, fills: Bool, ready: @escaping @MainActor @Sendable (NSImage) -> Void) -> () -> Void {
        let number = Double(photo.id.dropFirst()) ?? 0
        ready(NSImage(size: NSSize(width: 300, height: 200), flipped: false) { rect in
            NSGradient(starting: NSColor(hue: (number * 0.13).truncatingRemainder(dividingBy: 1), saturation: 0.6, brightness: 0.8, alpha: 1), ending: .black)!.draw(in: rect, angle: 60)
            return true
        })
        return {}
    }
    func video(of photo: Photo) async -> AVPlayerItem? { nil }
    func facts(of photo: Photo) async -> PhotoFacts { PhotoFacts(name: photo.id + ".jpg", lines: ["300 × 200"]) }
    func fileName(of photo: Photo) -> String { photo.id + ".jpg" }
    func write(_ photo: Photo, to url: URL) async throws { try Data(photo.id.utf8).write(to: url) }
    func originals(of photos: [Photo]) async throws -> [URL] {
        try await Task.sleep(for: delay)
        let folder = try FileOperations.makeTemporaryFolder()
        return try photos.map { let url = folder.appending(path: fileName(of: $0)); try Data($0.id.utf8).write(to: url); return url }
    }
}

extension AppTests {
    @MainActor @Suite(.serialized)
    struct PlacesTests {
        init() { setenv("COVE_PASTEBOARD", "cove-tests-\(getpid())", 1) }
        private func wait(_ condition: () -> Bool) async throws { try await AppTests.PasteTests.wait(condition) }
        private func fields(in view: NSView) -> [NSTextField] { view.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? fields(in: $0) } }
        private func cells(_ browser: BrowserWindowController) -> [PlaceCell] {
            func all(in view: NSView) -> [PlaceCell] { view.subviews.flatMap { ($0 as? PlaceCell).map { [$0] } ?? all(in: $0) } }
            browser.window?.layoutIfNeeded()
            return all(in: browser.sidebar.view)
        }

        /// A picture of a window for looking at, only when asked for.
        private func snapshot(_ view: NSView?, _ name: String) {
            guard let folder = ProcessInfo.processInfo.environment["COVE_PICTURES"], let view, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: image)
            try? image.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: name + ".png"))
        }

        @Test func diskBarsAndPlacesFollowTheSettings() async throws {
            let browser = BrowserWindowController(folder: FileManager.default.temporaryDirectory)
            defer { browser.window?.close() }
            // Tall enough for every place, however many disks are plugged in.
            browser.window?.setContentSize(NSSize(width: 1000, height: 1400))
            let sidebar = browser.sidebar
            func titles() -> [String] { cells(browser).compactMap { $0.textField?.stringValue } }
            try await wait { !sidebar.spaces.isEmpty && titles().contains("AirDrop") }
            let bars = cells(browser).filter { $0.bar.space != nil }
            #expect(!bars.isEmpty)
            #expect(bars.allSatisfy { !$0.bar.isHidden && $0.frame.height > 0 && ($0.toolTip ?? "").count > 5 })
            // The start disk is a disk; the home folder is not.
            #expect(bars.count < cells(browser).count)
            for name in ["AirDrop", Cove.text("Network"), Cove.text("Photo Library")] { #expect(titles().contains(name)) }
            // AirDrop and Photos are the first of the locations, below all favorites.
            func top(_ title: String) -> CGFloat? { cells(browser).first { $0.textField?.stringValue == title }.map { $0.convert($0.bounds, to: nil).maxY } }
            let airDrop = try #require(top("AirDrop")), photos = try #require(top(Cove.text("Photo Library"))), home = try #require(top(FileManager.default.displayName(atPath: NSHomeDirectory())))
            let movies = try #require(top(FileManager.default.displayName(atPath: URL.moviesDirectory.path)))
            #expect(movies > airDrop && airDrop > photos && photos > home)
            // None of these three is a folder.
            #expect(sidebar.places.allSatisfy { $0.1.isFileURL })

            let keys = [Settings.diskSpace, Settings.airDrop, Settings.network, Settings.photos, Settings.shelf]
            defer { for key in keys { UserDefaults.standard.removeObject(forKey: key) }; NotificationCenter.default.post(name: .settingsChanged, object: nil) }
            for key in keys { UserDefaults.standard.set(false, forKey: key) }
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
            try await wait { sidebar.spaces.isEmpty && !titles().contains("AirDrop") }
            for name in [Cove.text("Network"), Cove.text("Photo Library")] { #expect(!titles().contains(name)) }
            browser.window?.layoutIfNeeded()
            #expect(sidebar.shelf.view.isHidden && sidebar.shelf.view.frame.height == 0)
        }

        @Test func copyButtonBesideThePath() async throws {
            let bar = PathBar()
            bar.url = URL(filePath: "/Applications/Utilities", directoryHint: .isDirectory)
            bar.frame = NSRect(x: 0, y: 0, width: 400, height: 24)
            bar.layoutSubtreeIfNeeded()
            #expect(bar.copyButton.frame.minX == 0 && bar.copyButton.frame.width == 22)
            bar.copyButton.performClick(nil)
            #expect(NSPasteboard.forFiles.string(forType: .string) == "/Applications/Utilities")
        }

        @Test func cornersOfPicturesAreRound() throws {
            let context = try #require(CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(.init(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 80, height: 40))
            let image = ThumbnailStore.rounded(try #require(context.makeImage()), side: 40, scale: 2)
            #expect(image.size == NSSize(width: 40, height: 20))
            let pixels = NSBitmapImageRep(cgImage: try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
            #expect(try #require(pixels.colorAt(x: 0, y: 0)).alphaComponent < 0.1)
            #expect(try #require(pixels.colorAt(x: 40, y: 20)).alphaComponent > 0.9)
        }

        @Test func ownSymbolsAreDrawn() throws {
            var pictures = Set<Data>()
            for glyph in Glyph.allCases {
                #expect(glyph.image.isTemplate)
                let cell = NSImage(size: glyph.image.size, flipped: false) { rect in glyph.image.draw(in: rect); return true }
                pictures.insert(try #require(cell.tiffRepresentation))
            }
            #expect(pictures.count == Glyph.allCases.count)
            for kind in DriveKind.allCases { #expect(Glyph.image(Glyph.symbol(for: kind)) != nil) }
        }

        @Test func driveIconsCanBeChosen() async throws {
            let key = "DriveIconChoices", before = UserDefaults.standard.object(forKey: key)
            defer { UserDefaults.standard.set(before, forKey: key); NotificationCenter.default.post(name: .settingsChanged, object: nil) }
            let browser = BrowserWindowController(folder: FileManager.default.temporaryDirectory)
            defer { browser.window?.close() }
            /// The icon submenu of the start disk, which every Mac has.
            func submenu() -> NSMenu? {
                (0..<60).lazy.compactMap { row in
                    let menu = NSMenu()
                    browser.sidebar.fill(menu, row: row)
                    return menu.items.first { $0.title == Cove.text("Drive Icon") }?.submenu
                }.first
            }
            func chosen() -> String? { submenu()?.items.first { $0.state == .on }?.title }
            func pick(_ title: String) throws {
                let menu = try #require(submenu())
                menu.performActionForItem(at: menu.indexOfItem(withTitle: Cove.text(title)))
            }
            try await wait { submenu() != nil }
            #expect(submenu()?.items.filter { !$0.isSeparatorItem }.count == 11)
            try pick("Automatic")
            try await wait { chosen() == Cove.text("Automatic") }
            try pick("Memory Card")
            try await wait { chosen() == Cove.text("Memory Card") }
            // Still there in a new window, and gone after going back.
            #expect((UserDefaults.standard.dictionary(forKey: key)?.values.contains { $0 as? String == "sdcard" }) == true)
            try pick("Automatic")
            try await wait { chosen() == Cove.text("Automatic") }

            // Without different icons there is nothing to choose.
            defer { UserDefaults.standard.removeObject(forKey: Settings.driveIcons) }
            UserDefaults.standard.set(false, forKey: Settings.driveIcons)
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
            try await wait { submenu() == nil }
        }

        @Test func favoritesCanBeArranged() async throws {
            let before = UserDefaults.standard.object(forKey: "Favorites")
            defer { UserDefaults.standard.set(before, forKey: "Favorites"); NotificationCenter.default.post(name: .settingsChanged, object: nil) }
            let standard = Settings.standardFavorites, extra = FileManager.default.temporaryDirectory
            Settings.favorites = standard
            func names() -> [String] { Settings.favorites.map(\.path) }
            // A new folder between two others, then moved to the front and to the end.
            Settings.insertFavorites([extra], before: standard[2])
            #expect(names() == (standard[0...1] + [extra] + standard[2...]).map(\.path))
            Settings.insertFavorites([extra], before: standard[0])
            #expect(names() == ([extra] + standard).map(\.path))
            Settings.insertFavorites([extra], before: extra)
            #expect(names() == ([extra] + standard).map(\.path), "dropped where it was")
            Settings.insertFavorites([extra], before: nil)
            #expect(names() == (standard + [extra]).map(\.path))

            // Removing one of the usual ones with the right-click menu, and getting it back.
            let browser = BrowserWindowController(folder: extra)
            defer { browser.window?.close() }
            func menu(_ row: Int) -> NSMenu { let menu = NSMenu(); browser.sidebar.fill(menu, row: row); return menu }
            let remove = Cove.text("Remove from Sidebar"), restore = Cove.text("Restore Default Favorites")
            try await wait { menu(1).items.contains { $0.title == remove } && menu(0).items.contains { $0.title == restore } }
            menu(1).performActionForItem(at: menu(1).indexOfItem(withTitle: remove))
            #expect(names() == (standard.dropFirst() + [extra]).map(\.path))
            menu(0).performActionForItem(at: menu(0).indexOfItem(withTitle: restore))
            #expect(names() == (standard + [extra]).map(\.path))
        }

        @Test func networkIsAListInTheWindow() async throws {
            let browser = BrowserWindowController(folder: FileManager.default.temporaryDirectory)
            defer { browser.window?.close() }
            browser.network.search.looksAround = false
            let title = browser.window?.title
            browser.showNetwork(typing: false)
            #expect(browser.contentNetwork != nil && browser.window?.attachedSheet == nil && browser.window?.title == Cove.text("Network"))
            #expect(browser.sidebar.covering == .network)
            browser.showPhotos(nil)
            #expect(browser.contentNetwork == nil && browser.isShowingPhotos)
            browser.connectToServer(nil)
            #expect(browser.contentNetwork != nil && !browser.isShowingPhotos)
            browser.goBack(nil)
            #expect(browser.contentNetwork == nil && browser.sidebar.covering == nil && browser.window?.title == title)
        }

        @Test func everyServiceHasItsLogo() {
            for service in CloudService.all where !["webdav", "sftp"].contains(service.id) {
                #expect(Logo.image(service.id, side: 20) != nil, "\(service.id)")
            }
            for name in ["drive", "Dropbox", "Google Drive", "box", "protondrive", "mega", "nextcloud"] {
                let symbol = Logo.name(for: name)
                #expect(symbol.hasPrefix("logo.") && Glyph.image(symbol)?.isTemplate == true, "\(name)")
            }
            #expect(CloudService.all.filter { $0.app != nil }.count == 8)
        }

        @Test func appIconsAndTemplatesAreThere() throws {
            for icon in AppIcon.allCases { #expect(icon.dockPicture?.isValid == true && icon.preview?.isValid == true, "\(icon.rawValue)") }
            for kind in NewFile.standard {
                // Office files are archives, the others are really empty.
                #expect([.plain, .markdown].contains(kind) ? kind.contents.isEmpty : kind.contents.starts(with: Data("PK".utf8)), "\(kind.ending)")
            }
        }

        @Test func serverAddresses() {
            #expect(NetworkSearch.url("nas/filme")?.absoluteString == "smb://nas/filme")
            #expect(NetworkSearch.url("afp://alt.local")?.scheme == "afp")
            #expect(NetworkSearch.url("file:///etc") == nil && NetworkSearch.url("  ") == nil)
            #expect(NetworkSearch.Computer(id: "Büro Mac").url?.scheme == "smb")
        }

        /// Without rclone the window offers the download, but only after a service was chosen.
        @Test func cloudWindowOffersTheDownload() async throws {
            let form = CloudForm(nil)
            form.choose(.service(try #require(CloudService.all.first { $0.id == "drive" })))
            for (name, view) in [("download", AnyView(CloudSheet(form: form))), ("settings", AnyView(AppIconPicker().frame(width: 460)))] {
                let host = NSHostingView(rootView: view)
                host.frame.size = host.fittingSize
                let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: .darkAqua)
                window.contentView = host
                window.orderBack(nil)
                try await Task.sleep(for: .milliseconds(400))
                #expect(host.fittingSize.width > 300)
                snapshot(host, name)
                window.close()
            }
        }

        @Test func cloudFormAsksForWhatIsMissing() throws {
            let form = CloudForm(Rclone(tool: URL(filePath: "/usr/bin/false")))
            #expect(form.missing != nil)
            form.choose(.service(try #require(CloudService.all.first { $0.id == "dropbox" })))
            #expect(form.missing == nil && form.name == "Dropbox")
            form.name = "a/b"
            #expect(form.missing?.isEmpty == false)
            form.name = "Privat"
            form.isEncrypted = true
            #expect(form.missing != nil)
            form.password = "eins"
            form.repeated = "zwei"
            #expect(form.missing == Cove.text("The two passwords are different."))
            form.repeated = "eins"
            #expect(form.missing == nil)
            form.choose(.service(try #require(CloudService.all.first { $0.id == "sftp" })))
            #expect(form.missing != nil)
            form.values = ["host": "h", "user": "u"]
            #expect(form.missing == nil)
            form.choose(.existing(.init(name: "Alt", type: "drive")))
            form.isEncrypted = true
            #expect(form.name != "Alt")
            form.name = "Alt"
            form.password = "x"; form.repeated = "x"
            #expect(form.missing == Cove.text("Give the encrypted drive a name of its own."))
        }

        /// The whole way through the form, with a folder in the role of the cloud.
        @Test(.enabled(if: Rclone.find() != nil)) func cloudFormSetsUpAnEncryptedDrive() async throws {
            let root = FileManager.default.temporaryDirectory.appending(path: "CoveForm-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root.appending(path: "cloud"), withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let config = root.appending(path: "rclone.conf")
            try Data("[Wolke]\ntype = alias\nremote = \(root.path)/cloud\n".utf8).write(to: config)
            let rclone = Rclone(tool: try #require(Rclone.find()), config: config, drives: root.appending(path: "Drives"))
            let form = CloudForm(rclone)
            await form.load()
            #expect(form.remotes == [.init(name: "Wolke", type: "alias")])
            var done: [CloudDrives.Drive?] = []
            form.onDone = { done.append($0) }
            form.choose(.existing(form.remotes[0]))
            form.isEncrypted = true
            form.name = "Tresor"
            form.password = "test"; form.repeated = "test"
            form.start()
            try await wait { !done.isEmpty || form.problem != nil }
            #expect(form.problem == nil && done == [.init(name: "Tresor", isEncrypted: true)])
            #expect(try rclone.remotes().map(\.name) == ["Tresor", "Wolke"])

            // A server that doesn't exist: the reason is shown and nothing stays behind.
            let second = CloudForm(rclone)
            second.choose(.service(try #require(CloudService.all.first { $0.id == "webdav" })))
            second.values = ["url": "http://127.0.0.1:9/", "user": "u", "pass": "p"]
            second.name = "Kaputt"
            second.start()
            for _ in 0..<600 where second.problem == nil { try await Task.sleep(for: .milliseconds(100)) }
            #expect(second.problem != nil)
            second.cancel()
            #expect(try rclone.remotes().map(\.name) == ["Tresor", "Wolke"])
        }

        /// After a failed try with one service, nothing of it may end up under another one.
        @Test(.enabled(if: Rclone.find() != nil)) func cloudFormForgetsTheServiceBefore() async throws {
            let root = FileManager.default.temporaryDirectory.appending(path: "CoveForm-\(UUID().uuidString)", directoryHint: .isDirectory)
            for name in ["a/Tresor", "b"] { try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true) }
            defer { try? FileManager.default.removeItem(at: root) }
            try Data("fremd".utf8).write(to: root.appending(path: "a/Tresor/schon da.txt"))
            let config = root.appending(path: "rclone.conf")
            try Data().write(to: config)
            let rclone = Rclone(tool: try #require(Rclone.find()), config: config, drives: root.appending(path: "Drives"))
            func service(_ name: String) -> CloudService { CloudService(id: name, title: name, symbol: "cloud", type: "alias", values: ["remote": root.appending(path: name).path]) }
            func fill(_ form: CloudForm, _ name: String) {
                form.choose(.service(service(name)))
                form.isEncrypted = true
                form.name = "Privat"; form.folder = "Tresor"; form.password = "test"; form.repeated = "test"
            }
            for isEncrypted in [true, false] {
                let form = CloudForm(rclone)
                var done: [CloudDrives.Drive?] = []
                form.onDone = { done.append($0) }
                fill(form, "a")
                form.start()
                try await wait { form.problem != nil }
                #expect(try form.problem != nil && rclone.remotes().map(\.name) == ["Privat-alias"], "kept for a second try")
                fill(form, "b")
                form.isEncrypted = isEncrypted
                form.name = isEncrypted ? "Privat" : "Offen"
                form.start()
                try await wait { !done.isEmpty || form.problem != nil }
                #expect(form.problem == nil && done.first??.name == form.name, "\(form.problem ?? "-"), encrypted: \(isEncrypted)")
                let text = try String(contentsOf: config, encoding: .utf8)
                #expect(text.contains(root.appending(path: "b").path) && !text.contains(root.appending(path: "a").path))
                #expect(try rclone.remotes().map(\.name) == (isEncrypted ? ["Privat", "Privat-alias"] : ["Offen"]))
                try Data().write(to: config)
            }
        }

        /// The server takes the call and never answers. Cancelling must not leave a name behind that nobody sees.
        @Test(.enabled(if: Rclone.find() != nil)) func cancelledCloudFormLeavesNothing() async throws {
            let root = FileManager.default.temporaryDirectory.appending(path: "CoveCancel-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let config = root.appending(path: "rclone.conf")
            try Data("[Alt]\ntype = alias\nremote = \(root.path)\n".utf8).write(to: config)
            let silent = socket(AF_INET, SOCK_STREAM, 0)
            defer { close(silent) }
            var address = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let isOpen = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(silent, $0, length) == 0 && listen(silent, 8) == 0 && getsockname(silent, $0, &length) == 0 } }
            #expect(isOpen)
            let rclone = Rclone(tool: try #require(Rclone.find()), config: config, drives: root.appending(path: "Drives")), form = CloudForm(rclone)
            form.choose(.service(CloudService(id: "stumm", title: "Stumm", symbol: "cloud", type: "http", values: ["url": "http://127.0.0.1:\(address.sin_port.bigEndian)/"], fields: [])))
            var isDone = false
            form.onDone = { _ in isDone = true }
            form.start()
            func names() -> [String] { (try? rclone.remotes().map(\.name)) ?? [] }
            try await wait { names() == ["Alt", "Stumm"] }
            form.cancel()
            #expect(isDone)
            try await wait { names() == ["Alt"] }
        }

        /// Cancelled at any moment, also right at the end: there is never a drive without its settings.
        @Test(.enabled(if: Rclone.find() != nil)) func cancellingAtTheEndGivesNoDrive() async throws {
            let root = FileManager.default.temporaryDirectory.appending(path: "CoveLate-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let config = root.appending(path: "rclone.conf")
            try Data().write(to: config)
            let rclone = Rclone(tool: try #require(Rclone.find()), config: config, drives: root.appending(path: "Drives"))
            for step in 0..<12 {
                let form = CloudForm(rclone)
                form.choose(.service(CloudService(id: "da", title: "Da", symbol: "cloud", type: "alias", values: ["remote": root.path], fields: [])))
                form.name = "Da \(step)"
                var done: [CloudDrives.Drive?] = [], isCancelled = false, late = false
                form.onDone = { if isCancelled, $0 != nil { late = true }; done.append($0) }
                form.start()
                // The settings stand in the file, and the last question is on its way.
                for _ in 0..<400 where done.isEmpty && (try? String(contentsOf: config, encoding: .utf8))?.contains("Da \(step)") != true { try await Task.sleep(for: .milliseconds(5)) }
                try await Task.sleep(for: .milliseconds(step))
                guard done.isEmpty else { continue }
                isCancelled = true
                form.cancel()
                try await Task.sleep(for: .milliseconds(100))
                #expect(!late && done == [nil])
            }
        }

        /// Every window hears of changes in the photo library and knows the photos it shows.
        @Test func photosOfTwoWindows() {
            let one = BrowserWindowController(folder: .homeDirectory), other = BrowserWindowController(folder: .homeDirectory)
            defer { one.window?.close(); other.window?.close() }
            #expect(one.photoSource !== other.photoSource && one.photoSource === one.photoSource)
        }

        /// Drives go when Cove quits, unless the user allowed them to stay. Then they also come back by themselves.
        @Test(.enabled(if: Rclone.find() != nil && ProcessInfo.processInfo.environment["COVE_DRIVES"] != nil)) func quittingAndTheBackground() async throws {
            let root = FileManager.default.temporaryDirectory.appending(path: "CoveBackground-\(UUID().uuidString)", directoryHint: .isDirectory)
            let cloud = root.appending(path: "cloud", directoryHint: .isDirectory), config = root.appending(path: "rclone.conf")
            try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
            try Data("[Dauer]\ntype = alias\nremote = \(cloud.path)\n".utf8).write(to: config)
            let rclone = Rclone(tool: try #require(Rclone.find()), config: config, drives: CloudDrives.place, cache: root.appending(path: "cache"))
            let drives = CloudDrives.shared, saved = CloudDrives.saved, allowed = UserDefaults.standard.object(forKey: Settings.cloudInBackground)
            CloudDrives.tested = rclone
            CloudDrives.saved = [.init(name: "Dauer", isEncrypted: false)]
            defer {
                CloudDrives.tested = nil
                CloudDrives.saved = saved
                UserDefaults.standard.set(allowed, forKey: Settings.cloudInBackground)
                try? rclone.disconnect("Dauer")
                if !rclone.isConnected("Dauer") {
                    chmod(CloudDrives.place.appending(path: "Dauer").path, 0o700)
                    try? FileManager.default.removeItem(at: CloudDrives.place.appending(path: "Dauer"))
                    try? FileManager.default.removeItem(at: root)
                }
            }
            UserDefaults.standard.set(false, forKey: Settings.cloudInBackground)
            drives.connectAll()
            try await Task.sleep(for: .milliseconds(300))
            #expect(!rclone.isConnected("Dauer"), "not without permission")

            UserDefaults.standard.set(true, forKey: Settings.cloudInBackground)
            drives.connectAll()
            for _ in 0..<150 where !rclone.isConnected("Dauer") { try await Task.sleep(for: .milliseconds(100)) }
            #expect(rclone.isConnected("Dauer"))
            await drives.disconnectAll()
            #expect(rclone.isConnected("Dauer"), "stays when allowed")

            // A file saved right before quitting has to reach the cloud.
            try Data("eben noch".utf8).write(to: CloudDrives.place.appending(path: "Dauer/spaet.txt"))
            UserDefaults.standard.set(false, forKey: Settings.cloudInBackground)
            #expect(drives.hasConnected)
            await drives.disconnectAll()
            #expect(!rclone.isConnected("Dauer"))
            #expect((try? String(contentsOf: cloud.appending(path: "spaet.txt"), encoding: .utf8)) == "eben noch")

            // Quitting while it is still being connected leaves nothing behind either.
            let late = Task { await drives.connect("Dauer", window: nil) }
            try await wait { drives.connecting.contains("Dauer") }
            #expect(drives.hasConnected)
            await drives.disconnectAll()
            _ = await late.value
            #expect(!rclone.isConnected("Dauer") && !drives.hasConnected)

            // Removing a connected drive disconnects it. Whoever says no keeps both.
            defer { FileChanges.shared.answer = nil }
            await drives.connect("Dauer", window: nil)
            #expect(rclone.isConnected("Dauer"))
            FileChanges.shared.answer = { _ in .alertFirstButtonReturn }
            await drives.remove("Dauer", window: nil)
            #expect(rclone.isConnected("Dauer") && CloudDrives.saved.count == 1)
            FileChanges.shared.answer = { _ in .alertSecondButtonReturn }
            await drives.remove("Dauer", window: nil)
            #expect(!rclone.isConnected("Dauer") && CloudDrives.saved.isEmpty)
        }

        /// Deleting on a cloud drive asks each time, and only a clear yes deletes.
        @Test(.enabled(if: Rclone.find() != nil && ProcessInfo.processInfo.environment["COVE_DRIVES"] != nil)) func deletingOnACloudDriveAsksFirst() async throws {
            let root = FileManager.default.temporaryDirectory.appending(path: "CoveDelete-\(UUID().uuidString)", directoryHint: .isDirectory)
            let cloud = root.appending(path: "cloud", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
            for name in ["a.txt", "b.txt", "c.txt"] { try Data(name.utf8).write(to: cloud.appending(path: name)) }
            let config = root.appending(path: "rclone.conf")
            try Data("[Wolke]\ntype = alias\nremote = \(cloud.path)\n".utf8).write(to: config)
            let rclone = Rclone(tool: try #require(Rclone.find()), config: config, drives: CloudDrives.place, cache: root.appending(path: "cache"))
            let drive = try await Background.run { Result { try rclone.connect("Wolke") } }.get()
            let changes = FileChanges.shared
            var asked: [NSAlert] = [], reply = NSApplication.ModalResponse.alertFirstButtonReturn
            changes.answer = { asked.append($0); return reply }
            defer {
                changes.answer = nil
                try? rclone.disconnect("Wolke")
                if !rclone.isConnected("Wolke") {
                    chmod(drive.path, 0o700)
                    try? FileManager.default.removeItem(at: CloudDrives.place)
                    try? FileManager.default.removeItem(at: root)
                }
            }
            func names() throws -> [String] { try DirectoryReader.read(drive).map(\.name).sorted() }

            let undo = changes.undoName
            await changes.delete([drive.appending(path: "a.txt")], window: nil)
            #expect(asked.count == 1 && asked[0].messageText.contains("a.txt"))
            #expect(asked[0].buttons.map(\.title) == [Cove.text("Cancel"), Cove.text("Delete Permanently")])
            #expect(asked[0].buttons[0].keyEquivalent == "\u{1b}" && asked[0].buttons[1].keyEquivalent.isEmpty)
            #expect(try names() == ["a.txt", "b.txt", "c.txt"])

            reply = .alertSecondButtonReturn
            await changes.delete([drive.appending(path: "a.txt")], window: nil)
            #expect(asked.count == 2)
            #expect(try names() == ["b.txt", "c.txt"])
            await changes.delete(["b.txt", "c.txt"].map { drive.appending(path: $0) }, window: nil)
            #expect(asked.count == 3 && asked[2].messageText.contains("2"))
            #expect(try names().isEmpty)
            #expect(changes.undoName == undo)
            try await wait { (try? FileManager.default.contentsOfDirectory(atPath: cloud.path))?.isEmpty == true }

            #expect(CloudDrives.holds(drive.appending(path: "a.txt")) && !CloudDrives.holds(cloud.appending(path: "a.txt")))
        }

        /// On this Mac nothing changes: no question, and the item goes to the Trash.
        @Test func deletingOnThisMacStillUsesTheTrash() async throws {
            let changes = FileChanges.shared
            var asked = 0
            changes.answer = { _ in asked += 1; return .alertFirstButtonReturn }
            defer { changes.answer = nil }
            // An item that doesn't exist, so the real Trash stays as it is. The answer is the report about that.
            await changes.delete([FileManager.default.temporaryDirectory.appending(path: "CoveMissing-\(UUID().uuidString)")], window: nil)
            #expect(asked == 1)
        }

        @Test func photoLibraryInTheWindow() async throws {
            let folder = FileManager.default.temporaryDirectory.appending(path: "CovePhotos-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let browser = BrowserWindowController(folder: folder)
            defer { browser.window?.close() }
            browser.photoSource = PretendPhotos(60)
            browser.showPhotos(nil)
            #expect(browser.isShowingPhotos)
            let photos = try #require(browser.contentPhotos)
            try await wait { !photos.months.isEmpty }
            #expect(photos.months.flatMap(\.photos).count == 60 && photos.months.count > 5)
            browser.window?.layoutIfNeeded()
            photos.grid.layoutSubtreeIfNeeded()
            #expect(photos.grid.visibleItems().count > 5)
            snapshot(browser.window?.contentView, "photos")

            // Commands for files stay off, so nothing can happen to the hidden list.
            let trash = NSMenuItem(title: "", action: #selector(BrowserWindowController.newFolder(_:)), keyEquivalent: "")
            #expect(!browser.validateMenuItem(trash))

            photos.open(IndexPath(item: 0, section: 0))
            #expect(!photos.viewer.view.isHidden && photos.viewer.photo?.id == "p0" && photos.viewer.image.image != nil)
            photos.viewer.onMove?(1)
            #expect(photos.viewer.photo?.id == "p1")
            photos.viewer.onMove?(-1)
            photos.viewer.onMove?(-1)
            #expect(photos.viewer.photo?.id == "p0")
            photos.viewer.toggleFacts(nil)
            try await wait { photos.viewer.facts.stringValue.contains("p0.jpg") }
            snapshot(browser.window?.contentView, "viewer")

            // A copy of the original lands in a folder like any other copied file, and can be undone.
            photos.save(to: folder)
            try await wait { FileManager.default.fileExists(atPath: folder.appending(path: "p0.jpg").path) }
            try await wait { FileChanges.shared.activities.isEmpty }

            browser.goBack(nil)
            #expect(photos.viewer.view.isHidden && browser.isShowingPhotos)
            browser.goBack(nil)
            #expect(!browser.isShowingPhotos)
            browser.showPhotos(nil)
            photos.choose(Album(id: "f", title: "", kind: .favorites))
            try await wait { photos.months.flatMap(\.photos).count == 12 }
            browser.go(to: folder)
            #expect(!browser.isShowingPhotos)
        }

        /// The time between a click and the finished list, in a debug build. The app itself is faster.
        @Test func largeFolderAppearsQuickly() async throws {
            let folder = FileManager.default.temporaryDirectory.appending(path: "CoveLarge-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            for i in 0..<20_000 { #expect(FileManager.default.createFile(atPath: folder.path + "/Datei \(i * 7919 % 20_000).txt", contents: nil)) }
            let browser = BrowserWindowController(folder: FileManager.default.temporaryDirectory)
            defer { browser.window?.close() }
            guard let list = browser.window?.contentViewController.flatMap({ find($0) }) else { Issue.record("no list"); return }
            try await wait { list.root.children != nil }
            let clock = ContinuousClock(), start = clock.now
            browser.go(to: folder)
            while list.shownRoot.count != 20_000, clock.now - start < .seconds(10) { try await Task.sleep(for: .milliseconds(2)) }
            let shown = clock.now
            list.view.layoutSubtreeIfNeeded()
            let drawn = clock.now
            list.filter = "datei 12"
            let filtered = clock.now
            print("SPEED shown \(shown - start), laid out \(drawn - shown), filtered \(filtered - drawn)")
            // The machines at GitHub are much slower and busy with other things.
            #expect(filtered - start < .seconds(ProcessInfo.processInfo.environment["CI"] == nil ? 2 : 10))
        }

        private func find(_ controller: NSViewController) -> FolderViewController? {
            controller as? FolderViewController ?? controller.children.lazy.compactMap { find($0) }.first
        }

        @Test func photosWithoutPermission() async throws {
            let source = PretendPhotos(3)
            source.isAllowed = false
            let photos = PhotosViewController(source)
            photos.loadViewIfNeeded()
            photos.load()
            try await wait { fields(in: photos.view).contains { $0.stringValue == Cove.text("Cove may not see your photos yet. Allow it under Privacy & Security, Photos.") && !$0.isHidden } }
        }

        /// Two copies at once, and another album in between: in the end the real number stands there.
        @Test func photoCountAfterCopies() async throws {
            let source = PretendPhotos(60), photos = PhotosViewController(source)
            photos.loadViewIfNeeded()
            photos.load()
            func says(_ words: String) -> Bool { fields(in: photos.view).contains { $0.stringValue == words } }
            let waiting = Cove.text("Getting the originals …")
            try await wait { says(Cove.text("%lld items", Int64(60))) }
            photos.grid.selectionIndexPaths = [IndexPath(item: 0, section: 0)]
            source.delay = .milliseconds(150)
            photos.copy(nil)
            source.delay = .milliseconds(400)
            photos.copy(nil)
            #expect(says(waiting))
            photos.choose(Album(id: "f", title: "", kind: .favorites))
            try await wait { photos.months.flatMap(\.photos).count == 12 }
            #expect(says(waiting))
            try await wait { !says(waiting) }
            #expect(says(Cove.text("%lld items", Int64(12))))
        }

        @Test func largeLibraryIsSortedIntoMonthsQuickly() {
            let photos = (0..<50_000).map { Photo(id: "\($0)", date: Date(timeIntervalSince1970: 1_790_000_000 - Double($0) * 7_000)) } + [Photo(id: "ohne", date: nil)]
            let clock = ContinuousClock(), start = clock.now
            let months = PhotosViewController.byMonth(photos)
            #expect(months.map(\.photos.count).reduce(0, +) == 50_001 && months.last?.photos.count == 1)
            #expect(clock.now - start < .seconds(1))
        }
    }
}
