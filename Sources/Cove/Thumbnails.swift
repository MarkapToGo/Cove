import AppKit
import CoveCore
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Small previews of pictures, documents and movies for the icon view.
final class ThumbnailStore {
    static let shared = ThumbnailStore()

    final class Request {
        fileprivate var work: QLThumbnailGenerator.Request?
        fileprivate(set) var isDone = false
        fileprivate var isCancelled = false

        func cancel() {
            isCancelled = true
            if let work, !isDone { QLThumbnailGenerator.shared.cancel(work) }
        }
    }

    private struct Loaded: @unchecked Sendable { let image: NSImage? }
    private let images = NSCache<NSString, NSImage>()

    private init() { images.countLimit = 1500 }

    func request(for item: FileItem, side: CGFloat, scale: CGFloat, ready: @escaping (NSImage) -> Void) -> Request? {
        // Folders and apps have no size here, and nothing to preview.
        guard let size = item.size, size > 0 else { return nil }
        let request = Request()
        // A changed file gets a new preview.
        let key = "\(item.url.path)|\(item.modified?.timeIntervalSince1970 ?? 0)|\(size)|\(side)|\(scale)" as NSString
        if let image = images.object(forKey: key) {
            request.isDone = true
            ready(image)
            return request
        }
        let url = item.url
        Task {
            // Files that are only in the cloud keep their plain icon. A preview would download them.
            guard await Background.run({ Self.isOnDisk(url) }), !request.isCancelled else { return }
            let work = QLThumbnailGenerator.Request(
                fileAt: url, size: CGSize(width: side, height: side), scale: scale, representationTypes: .thumbnail
            )
            // Pictures and movies show just themselves. Documents look like a sheet of paper.
            let isPicture = Self.isPicture(url)
            work.iconMode = !isPicture
            request.work = work
            let loaded = await withCheckedContinuation { continuation in
                QLThumbnailGenerator.shared.generateBestRepresentation(for: work) { @Sendable found, _ in
                    continuation.resume(returning: Loaded(image: isPicture ? found.map { Self.rounded($0.cgImage, side: side, scale: scale) } : found?.nsImage))
                }
            }
            guard let image = loaded.image, !request.isCancelled else { return }
            request.isDone = true
            images.setObject(image, forKey: key)
            ready(image)
        }
        return request
    }

    /// Slightly round corners, a little more on larger previews.
    nonisolated static func rounded(_ picture: CGImage, side: CGFloat, scale: CGFloat) -> NSImage {
        let size = NSSize(width: CGFloat(picture.width) / scale, height: CGFloat(picture.height) / scale)
        let whole = CGRect(x: 0, y: 0, width: picture.width, height: picture.height)
        guard let context = CGContext(
            data: nil, width: picture.width, height: picture.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return NSImage(cgImage: picture, size: size) }
        let radius = min(max(2.5, side * 0.07) * scale, whole.width / 2, whole.height / 2)
        context.addPath(CGPath(roundedRect: whole, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.clip()
        context.draw(picture, in: whole)
        return NSImage(cgImage: context.makeImage() ?? picture, size: size)
    }

    nonisolated static func isPicture(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .movie)
    }

    nonisolated private static func isOnDisk(_ url: URL) -> Bool {
        if CloudDrives.holds(url) { return false }
        var info = stat()
        return lstat(url.path(percentEncoded: false), &info) == 0 && info.st_flags & UInt32(SF_DATALESS) == 0
    }
}
