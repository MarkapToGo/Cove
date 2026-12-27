import AppKit
import AVFoundation
import CoveCore
import Photos

nonisolated struct Photo: Sendable, Equatable {
    let id: String
    let date: Date?
    var seconds: Double = 0
    var isVideo = false
    var isFavorite = false
}

nonisolated struct Album: Sendable, Equatable {
    enum Kind: Sendable, Equatable { case all, favorites, videos, screenshots, own }
    let id: String, title: String
    var kind = Kind.own
}

/// Facts about one photo, for the info panel.
nonisolated struct PhotoFacts: Sendable, Equatable {
    var name = "", lines: [String] = []
}

/// Where photos come from: the Mac's photo library, or made-up ones in tests. Only looks and copies, never changes anything.
protocol PhotoSource: AnyObject {
    /// Asks macOS for permission the first time. False if the user said no.
    func allow() async -> Bool
    func albums() async -> [Album]
    /// Newest first.
    func photos(in album: Album) async -> [Photo]
    /// May call back twice: first with a rough picture, then with a sharp one.
    func picture(of photo: Photo, side: CGFloat, fills: Bool, ready: @escaping @MainActor @Sendable (NSImage) -> Void) -> () -> Void
    func video(of photo: Photo) async -> AVPlayerItem?
    func facts(of photo: Photo) async -> PhotoFacts
    /// Copies of the original files in a folder of their own.
    func originals(of photos: [Photo]) async throws -> [URL]
    func fileName(of photo: Photo) -> String
    func write(_ photo: Photo, to url: URL) async throws
    var onChange: (() -> Void)? { get set }
}

/// The photo library of the Photos app. Every window has its own, so that each hears of changes and knows the photos it shows.
final class PhotoLibrary: NSObject, PhotoSource, PHPhotoLibraryChangeObserver {
    private nonisolated struct Box<T>: @unchecked Sendable { let value: T }
    private let images = PHCachingImageManager()
    private var assets: [String: PHAsset] = [:]
    private var isWatching = false
    var onChange: (() -> Void)?

    isolated deinit { if isWatching { PHPhotoLibrary.shared().unregisterChangeObserver(self) } }

    func allow() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { return false }
        if !isWatching { isWatching = true; PHPhotoLibrary.shared().register(self) }
        return true
    }

    nonisolated func photoLibraryDidChange(_ change: PHChange) { Task { @MainActor in self.onChange?() } }

    func albums() async -> [Album] {
        let fixed: [Album] = [
            .init(id: "all", title: text("All Photos"), kind: .all), .init(id: "favorites", title: text("Favorites"), kind: .favorites),
            .init(id: "videos", title: text("Videos"), kind: .videos), .init(id: "screenshots", title: text("Screenshots"), kind: .screenshots),
        ]
        let own = await Background.run { () -> [Album] in
            var found: [Album] = []
            PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil).enumerateObjects { album, _, _ in
                found.append(Album(id: album.localIdentifier, title: album.localizedTitle ?? ""))
            }
            return found.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        return fixed + own
    }

    func photos(in album: Album) async -> [Photo] {
        let box = await Background.run { () -> Box<([Photo], [String: PHAsset])> in
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            var found: PHFetchResult<PHAsset>?
            switch album.kind {
            case .all: found = PHAsset.fetchAssets(with: options)
            case .favorites:
                options.predicate = NSPredicate(format: "favorite == YES")
                found = PHAsset.fetchAssets(with: options)
            case .videos: found = PHAsset.fetchAssets(with: .video, options: options)
            case .screenshots:
                options.predicate = NSPredicate(format: "(mediaSubtypes & %d) != 0", PHAssetMediaSubtype.photoScreenshot.rawValue)
                found = PHAsset.fetchAssets(with: options)
            case .own:
                found = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [album.id], options: nil).firstObject.map { PHAsset.fetchAssets(in: $0, options: options) }
            }
            var photos: [Photo] = [], assets: [String: PHAsset] = [:]
            photos.reserveCapacity(found?.count ?? 0)
            found?.enumerateObjects { asset, _, _ in
                let id = asset.localIdentifier
                photos.append(Photo(id: id, date: asset.creationDate, seconds: asset.duration, isVideo: asset.mediaType == .video, isFavorite: asset.isFavorite))
                assets[id] = asset
            }
            return Box(value: (photos, assets))
        }
        // Photos of the album before stay known: some may still be copied or dragged.
        assets.merge(box.value.1) { _, new in new }
        return box.value.0
    }

    func picture(of photo: Photo, side: CGFloat, fills: Bool, ready: @escaping @MainActor @Sendable (NSImage) -> Void) -> () -> Void {
        guard let asset = assets[photo.id] else { return {} }
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = fills ? .fast : .exact
        options.isNetworkAccessAllowed = true
        // Called on the main thread, because it was asked for there.
        let request = images.requestImage(
            for: asset, targetSize: CGSize(width: side, height: side), contentMode: fills ? .aspectFill : .aspectFit, options: options
        ) { @Sendable image, _ in
            let box = Box(value: image)
            if Thread.isMainThread { MainActor.assumeIsolated { if let image = box.value { ready(image) } } }
            else { Task { @MainActor in if let image = box.value { ready(image) } } }
        }
        return { [images] in images.cancelImageRequest(request) }
    }

    func video(of photo: Photo) async -> AVPlayerItem? {
        guard let asset = assets[photo.id] else { return nil }
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        return await withCheckedContinuation { (continuation: CheckedContinuation<Box<AVPlayerItem?>, Never>) in
            images.requestPlayerItem(forVideo: asset, options: options) { @Sendable item, _ in continuation.resume(returning: Box(value: item)) }
        }.value
    }

    /// The edited version if there is one, otherwise the original.
    nonisolated private static func file(of asset: PHAsset) -> PHAssetResource? {
        let files = PHAssetResource.assetResources(for: asset)
        let wanted: [PHAssetResourceType] = asset.mediaType == .video ? [.fullSizeVideo, .video] : [.fullSizePhoto, .photo]
        return wanted.lazy.compactMap { type in files.first { $0.type == type } }.first ?? files.first
    }

    /// Edited versions are all called "FullSizeRender", so the name comes from the original.
    nonisolated private static func name(of asset: PHAsset, _ file: PHAssetResource) -> String {
        let original = PHAssetResource.assetResources(for: asset).first { $0.type == .photo || $0.type == .video }?.originalFilename ?? file.originalFilename
        let ending = (file.originalFilename as NSString).pathExtension
        return ending.isEmpty ? original : (original as NSString).deletingPathExtension + "." + ending
    }

    func facts(of photo: Photo) async -> PhotoFacts {
        guard let asset = assets[photo.id] else { return PhotoFacts() }
        let box = Box(value: asset)
        let (name, details) = await Background.run { () -> (String, [String]) in
            let asset = box.value
            var lines = ["\(asset.pixelWidth) × \(asset.pixelHeight)"]
            // The camera is written in the picture itself. Only looked up if the picture is on this Mac.
            let options = PHImageRequestOptions()
            options.isSynchronous = true
            if asset.mediaType == .image {
                PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                    guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
                          let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return }
                    lines.append(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))
                    let camera = all[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:], shot = all[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
                    if let model = camera[kCGImagePropertyTIFFModel] as? String { lines.append(model) }
                    var settings: [String] = []
                    if let value = shot[kCGImagePropertyExifFNumber] as? Double { settings.append("ƒ/\(value.formatted())") }
                    if let value = shot[kCGImagePropertyExifExposureTime] as? Double, value > 0 { settings.append(value < 1 ? "1/\(Int((1 / value).rounded())) s" : "\(value.formatted()) s") }
                    if let value = (shot[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first { settings.append("ISO \(value)") }
                    if !settings.isEmpty { lines.append(settings.joined(separator: "   ")) }
                }
            }
            return (Self.file(of: asset).map { Self.name(of: asset, $0) } ?? "", lines)
        }
        return PhotoFacts(name: name, lines: [photo.date?.formatted(date: .long, time: .shortened)].compactMap(\.self) + details)
    }

    func fileName(of photo: Photo) -> String {
        guard let asset = assets[photo.id], let file = Self.file(of: asset) else { return "Photo" }
        return Self.name(of: asset, file).replacing("/", with: ":")
    }

    func write(_ photo: Photo, to url: URL) async throws {
        guard let asset = assets[photo.id], let file = Self.file(of: asset) else { throw CocoaError(.fileNoSuchFile) }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        try await PHAssetResourceManager.default().writeData(for: file, toFile: url, options: options)
    }

    func originals(of photos: [Photo]) async throws -> [URL] {
        let folder = try FileOperations.makeTemporaryFolder()
        var urls: [URL] = [], used = Set<String>()
        for photo in photos {
            guard assets[photo.id] != nil else { continue }
            var name = fileName(of: photo), number = 2
            let plain = name as NSString
            while !used.insert(name.lowercased()).inserted { name = "\(plain.deletingPathExtension) \(number).\(plain.pathExtension)"; number += 1 }
            let url = folder.appending(path: name)
            try await write(photo, to: url)
            urls.append(url)
        }
        return urls
    }
}
