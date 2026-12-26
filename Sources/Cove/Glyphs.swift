import AppKit
import CoveCore

/// Symbols that Apple's collection lacks, drawn in the same style: thin lines, one colour.
nonisolated enum Glyph: String, CaseIterable {
    case dropbox = "cove.dropbox"
    /// In the shape of Apple's drives, with a mark on the lid.
    case nvme = "cove.nvme", ssd = "cove.ssd", hardDisk = "cove.harddisk", stick = "cove.stick"
    /// The parts themselves: a board, a flat case, a platter with its arm.
    case nvmePart = "cove.nvme.part", ssdPart = "cove.ssd.part", hardDiskPart = "cove.harddisk.part", stickPart = "cove.stick.part"

    static func symbol(for kind: DriveKind) -> String {
        switch kind {
        case .internal: "internaldrive"
        case .nvme: nvmePart.rawValue
        case .ssd: ssdPart.rawValue
        case .hardDisk: hardDiskPart.rawValue
        case .stick: stickPart.rawValue
        case .card: "sdcard"
        case .disc: "opticaldisc"
        case .image: "externaldrive"
        }
    }

    /// One of Cove's own symbols, a logo in one colour ("logo.drive"), or one of Apple's.
    static func image(_ name: String) -> NSImage? {
        if name.hasPrefix("logo.") { return Logo.symbol(String(name.dropFirst(5))) ?? NSImage(systemSymbolName: "cloud", accessibilityDescription: nil) }
        return Glyph(rawValue: name).map(\.image) ?? NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    var image: NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: true) { _ in draw(); return true }
        image.isTemplate = true
        return image
    }

    private func draw() {
        NSColor.black.set()
        func line(_ path: NSBezierPath, _ width: CGFloat = 1.3) { path.lineWidth = width; path.lineCapStyle = .round; path.lineJoinStyle = .round; path.stroke() }
        func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: height), xRadius: radius, yRadius: radius) }
        func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) { NSBezierPath(ovalIn: NSRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius)).fill() }
        func stroke(_ points: [(CGFloat, CGFloat)], _ width: CGFloat = 1.3) {
            let path = NSBezierPath()
            for (index, point) in points.enumerated() { let point = NSPoint(x: point.0, y: point.1); if index == 0 { path.move(to: point) } else { path.line(to: point) } }
            line(path, width)
        }
        /// Corners rounded evenly.
        func shape(_ points: [(CGFloat, CGFloat)], _ radius: CGFloat) -> NSBezierPath {
            let path = NSBezierPath(), points = points.map { NSPoint(x: $0.0, y: $0.1) }
            path.move(to: NSPoint(x: (points[0].x + points[points.count - 1].x) / 2, y: (points[0].y + points[points.count - 1].y) / 2))
            for index in points.indices { path.appendArc(from: points[index], to: points[(index + 1) % points.count], radius: radius) }
            path.close()
            return path
        }
        func drive() {
            line(shape([(5.2, 3.1), (14.8, 3.1), (18.4, 10.4), (18.4, 15), (1.6, 15), (1.6, 10.4)], 2.2), 1.25)
            stroke([(2.5, 9.7), (17.5, 9.7)], 1.2)
            dot(15.3, 12.4, 0.95)
        }
        switch self {
        case .nvme:
            drive()
            let bolt = NSBezierPath()
            for (index, (x, y)) in [(10.9, 3.9), (7.5, 6.9), (9.6, 6.9), (9.1, 8.9), (12.5, 5.9), (10.4, 5.9)].enumerated() { if index == 0 { bolt.move(to: NSPoint(x: x, y: y)) } else { bolt.line(to: NSPoint(x: x, y: y)) } }
            bolt.close()
            bolt.fill()
        case .ssd:
            drive()
            shape([(7.7, 4.9), (12.3, 4.9), (13, 7.9), (7, 7.9)], 0.5).fill()
        case .hardDisk:
            drive()
            line(NSBezierPath(ovalIn: NSRect(x: 6.7, y: 4.6, width: 6.6, height: 3.5)), 1.05)
            dot(10, 6.35, 0.7)
        case .stick:
            line(shape([(6.6, 1.9), (13.4, 1.9), (13.4, 5.6), (6.6, 5.6)], 0.6), 1.25)
            line(shape([(4.9, 5.6), (15.1, 5.6), (15.1, 16.1), (4.9, 16.1)], 2), 1.25)
            dot(10, 13, 0.95)
        case .dropbox:
            // The open box: four diamonds and the lower tip.
            for (x, y) in [(6.0, 5.63), (18, 5.63), (6, 13.27), (18, 13.27), (12, 18.37)] {
                let diamond = NSBezierPath(), scale = 0.75, left = 1.0
                for (index, corner) in [(x, y - 3.82), (x + 6, y), (x, y + 3.82), (x - 6, y)].enumerated() {
                    let point = NSPoint(x: left + corner.0 * scale, y: corner.1 * scale)
                    if index == 0 { diamond.move(to: point) } else { diamond.line(to: point) }
                }
                diamond.close()
                diamond.fill()
            }
        case .nvmePart:
            // A slim board with contacts at one end and two chips.
            line(box(1.2, 5.2, 17.6, 7.6, 1.4))
            for y in [7.2, 9, 10.8] { stroke([(3, y), (4.4, y)], 1) }
            box(6.4, 7.2, 4.4, 3.6, 0.7).fill()
            box(12.2, 7.2, 4.4, 3.6, 0.7).fill()
        case .ssdPart:
            // A flat case with a screw in each corner and a label.
            line(box(2.2, 2.7, 15.6, 12.6, 2.2))
            for (x, y) in [(4.7, 5.2), (15.3, 5.2), (4.7, 12.8), (15.3, 12.8)] { dot(x, y, 0.75) }
            line(box(6.9, 6.7, 6.2, 4.6, 0.8), 1.1)
        case .hardDiskPart:
            // The platter and the arm.
            line(box(3.6, 1.2, 12.8, 15.6, 2.2))
            line(NSBezierPath(ovalIn: NSRect(x: 5.8, y: 3.2, width: 8.4, height: 8.4)), 1.2)
            dot(10, 7.4, 1.1)
            stroke([(6.4, 14.2), (9, 10.2)], 1.3)
            dot(6.4, 14.2, 1)
        case .stickPart:
            line(box(1.4, 5, 11.4, 8, 2))
            line(box(12.8, 6.4, 5.4, 5.2, 0.6))
            dot(5, 9, 1)
        }
    }
}

/// The logos of cloud services, from Resources/Logos. They only name the service they belong to.
nonisolated enum Logo {
    /// In its own colours, fitted into a square.
    static func image(_ service: String, side: CGFloat) -> NSImage? { load(service, NSSize(width: side, height: side)) }

    /// In one colour, for the sidebar.
    static func symbol(_ service: String) -> NSImage? {
        if service == "dropbox" { return Glyph.dropbox.image }
        let image = load(service + "-mono", NSSize(width: 18, height: 17))
        image?.isTemplate = true
        return image
    }

    /// The symbol for a drive, by rclone's name for the service or the name of its folder.
    static func name(for service: String) -> String {
        let service = service.lowercased().replacing(" ", with: "")
        for (start, logo) in [("dropbox", "logo.dropbox"), ("googledrive", "logo.drive"), ("drive", "logo.drive"), ("onedrive", "cloud.fill"), ("box", "logo.box"), ("protondrive", "logo.protondrive"), ("mega", "logo.mega"), ("nextcloud", "logo.nextcloud"), ("sftp", "terminal"), ("webdav", "globe"), ("s3", "server.rack")] where service.hasPrefix(start) { return logo }
        return "cloud"
    }

    private static func load(_ file: String, _ size: NSSize) -> NSImage? {
        // Tests and "swift run" have no app around them.
        let folder = [Bundle.main.resourceURL, URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "Resources")]
        guard let logo = folder.lazy.compactMap({ $0.flatMap { NSImage(contentsOf: $0.appending(path: "Logos/\(file).svg")) } }).first, logo.size.width > 0 else { return nil }
        let scale = min(size.width / logo.size.width, size.height / logo.size.height), fitted = NSSize(width: logo.size.width * scale, height: logo.size.height * scale)
        return NSImage(size: size, flipped: false) { _ in
            logo.draw(in: NSRect(x: (size.width - fitted.width) / 2, y: (size.height - fitted.height) / 2, width: fitted.width, height: fitted.height))
            return true
        }
    }
}
