import AppKit
import SwiftUI

/// The app icons to choose from. The pictures are in Resources/AppIcons, drawn by scripts/make-icons.py.
enum AppIcon: String, CaseIterable, Identifiable {
    case standard, finder, deep, inverted, night, graphite, mint, wink

    static let key = "AppIcon"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: text("Standard")
        case .finder: text("Finder Blue")
        case .deep: text("Deep Blue")
        case .inverted: text("Blue Folder")
        case .night: text("Night")
        case .graphite: text("Graphite")
        case .mint: text("Mint")
        case .wink: text("Wink")
        }
    }

    private func file(_ name: String) -> NSImage? {
        let folders = [Bundle.main.resourceURL, URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "Resources")]
        return folders.lazy.compactMap { $0.flatMap { NSImage(contentsOf: $0.appending(path: "AppIcons/\(name).png")) } }.first
    }

    static let previewSide: CGFloat = 64
    /// Drawn for exactly this size, so nothing has to be scaled.
    var preview: NSImage? {
        let image = file(rawValue + "-small")
        image?.size = NSSize(width: Self.previewSide, height: Self.previewSide)
        return image
    }

    /// Icons in the Dock have a margin: the picture fills 824 of 1024 points. Without it, it would look bigger than all others.
    var dockPicture: NSImage? {
        guard let image = file(rawValue) else { return nil }
        return NSImage(size: NSSize(width: 1024, height: 1024), flipped: false) { canvas in
            NSGraphicsContext.current?.imageInterpolation = .high
            image.draw(in: canvas.insetBy(dx: 100, dy: 100))
            return true
        }
    }

    static var chosen: AppIcon { UserDefaults.standard.string(forKey: key).flatMap(AppIcon.init) ?? .standard }

    /// Shown in the Dock and in windows while Cove is open. Nil is the icon that is built in.
    static func apply() { NSApp.applicationIconImage = chosen == .standard ? nil : chosen.dockPicture }
}

struct AppIconPicker: View {
    @AppStorage(AppIcon.key) private var chosen = AppIcon.standard.rawValue

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
            ForEach(AppIcon.allCases) { icon in
                Button { chosen = icon.rawValue } label: {
                    VStack(spacing: 4) {
                        Image(nsImage: icon.preview ?? NSImage()).frame(width: AppIcon.previewSide, height: AppIcon.previewSide)
                            .padding(4)
                            .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(.tint, lineWidth: chosen == icon.rawValue ? 2.5 : 0) }
                        Text(icon.title).font(.caption).foregroundStyle(chosen == icon.rawValue ? .primary : .secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen == icon.rawValue ? .isSelected : [])
            }
        }
        .padding(.vertical, 6)
        .onChange(of: chosen) { AppIcon.apply() }
    }
}
