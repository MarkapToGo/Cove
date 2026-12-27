import AppKit
import CoreText
import CoveCore

/// All open fonts.
final class FontWindows {
    static let shared = FontWindows()
    private(set) var open: [FontWindowController] = []
    /// Where the fonts of this user are. Tests use another place.
    static var folder = URL.libraryDirectory.appending(path: "Fonts", directoryHint: .isDirectory)

    private nonisolated static let endings: Set<String> = ["ttf", "otf", "ttc", "otc", "dfont", "woff", "woff2"]
    nonisolated static func isFont(_ url: URL) -> Bool { endings.contains(url.pathExtension.lowercased()) }

    private nonisolated struct Styles: @unchecked Sendable { let all: [CTFontDescriptor] }

    /// False if there is no font in the file.
    func show(_ url: URL, beside other: NSWindow?) async -> Bool {
        if let known = open.first(where: { $0.url == url }) { known.window?.makeKeyAndOrderFront(nil); return true }
        // Only read, not made available to any program.
        let styles = await Background.run { Styles(all: CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] ?? []) }.all
        guard !styles.isEmpty else { return false }
        if let known = open.first(where: { $0.url == url }) { known.window?.makeKeyAndOrderFront(nil); return true }
        let controller = FontWindowController(url, styles)
        controller.onClose = { [weak self, weak controller] in self?.open.removeAll { $0 === controller } }
        if let other = open.last?.window ?? other { controller.window?.setFrameTopLeftPoint(NSPoint(x: other.frame.minX + 40, y: other.frame.maxY - 40)) } else { controller.window?.center() }
        open.append(controller)
        controller.window?.makeKeyAndOrderFront(nil)
        return true
    }
}

/// How a font looks: its letters, an own text in many sizes, and all its signs.
final class FontWindowController: ScaledWindowController, NSWindowDelegate, NSTextFieldDelegate {
    private static let mostSigns = 600

    let url: URL
    var onClose: (() -> Void)?
    private let styles: [CTFontDescriptor]
    private(set) var chosen = 0
    let sheet: NSTextView, sample = NSTextField(), install = NSButton()
    private let picker = NSPopUpButton()

    init(_ url: URL, _ styles: [CTFontDescriptor]) {
        self.url = url
        self.styles = styles
        let scroll = NSTextView.scrollableTextView()
        guard let sheet = scroll.documentView as? NSTextView else { fatalError("a text view is inside") }
        self.sheet = sheet
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        super.init(window: window)
        window.title = url.lastPathComponent
        window.representedURL = url
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 480, height: 300)
        window.tabbingMode = .disallowed
        window.delegate = self

        sheet.isEditable = false
        sheet.isRichText = true
        sheet.textContainerInset = NSSize(width: 22, height: 18)
        sample.placeholderString = text("Your own text")
        sample.delegate = self
        sample.setContentHuggingPriority(.defaultLow, for: .horizontal)
        picker.addItems(withTitles: styles.map { Self.name(CTFontCreateWithFontDescriptor($0, 12, nil), kCTFontFullNameKey) ?? url.lastPathComponent }.enumerated().map { "\($0.offset + 1). \($0.element)" })
        picker.target = self
        picker.action = #selector(styleChosen(_:))
        picker.isHidden = styles.count < 2
        install.bezelStyle = .push
        install.target = self
        install.action = #selector(installFont(_:))
        // Web pages bring these along. macOS does not take them.
        install.isHidden = ["woff", "woff2"].contains(url.pathExtension.lowercased())

        let bar = NSStackView(views: [picker, sample, ScaleControl.make(), install]), line = NSBox()
        bar.spacing = 10
        bar.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        line.boxType = .separator
        let holder = NSView()
        for part in [bar, line, scroll] as [NSView] { part.translatesAutoresizingMaskIntoConstraints = false; holder.addSubview(part) }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: holder.topAnchor), bar.leadingAnchor.constraint(equalTo: holder.leadingAnchor), bar.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            line.topAnchor.constraint(equalTo: bar.bottomAnchor), line.leadingAnchor.constraint(equalTo: holder.leadingAnchor), line.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: line.bottomAnchor), scroll.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: holder.trailingAnchor), scroll.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            picker.widthAnchor.constraint(lessThanOrEqualToConstant: 260),
        ])
        window.contentView = holder
        window.setContentSize(NSSize(width: 760, height: 640))
        // Installed or taken away while the window is open.
        NotificationCenter.default.addObserver(self, selector: #selector(showState), name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(draw), name: Scale.changed, object: nil)
        draw()
        showState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self)
        onClose?()
    }

    private static func name(_ font: CTFont, _ key: CFString) -> String? {
        (CTFontCopyLocalizedName(font, key, nil) as String?).flatMap { $0.isEmpty ? nil : $0 }
    }

    // MARK: Showing

    @objc private func styleChosen(_ sender: NSPopUpButton) { choose(sender.indexOfSelectedItem) }
    func choose(_ style: Int) {
        guard styles.indices.contains(style) else { return }
        chosen = style
        picker.selectItem(at: style)
        draw()
    }
    func controlTextDidChange(_ notification: Notification) { draw() }

    /// Only signs the font has. Others would come from another font and look as if they were part of it.
    static func only(_ text: String, in set: CharacterSet) -> String {
        String(text.filter { sign in sign.isWhitespace || sign.unicodeScalars.allSatisfy(set.contains) })
    }

    @objc private func draw() {
        let descriptor = styles[chosen], font = CTFontCreateWithFontDescriptor(descriptor, 24, nil), set = CTFontCopyCharacterSet(font) as CharacterSet
        let page = NSMutableAttributedString(), space = NSMutableParagraphStyle()
        space.paragraphSpacing = 10
        func add(_ text: String, _ size: CGFloat) {
            let text = Self.only(text, in: set)
            guard text.contains(where: { !$0.isWhitespace }) else { return }
            page.append(NSAttributedString(string: text + "\n", attributes: [.font: CTFontCreateWithFontDescriptor(descriptor, size * Scale.factor, nil), .foregroundColor: NSColor.labelColor, .paragraphStyle: space]))
        }
        func note(_ text: String) {
            page.append(NSAttributedString(string: text + "\n", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: space]))
        }
        add("ABCDEFGHIJKLMNOPQRSTUVWXYZ\nabcdefghijklmnopqrstuvwxyz\nÄÖÜäöüß éèñç\n0123456789 .,:;!?&@€$%()", 28)
        let own = sample.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), line = own.isEmpty ? text("The quick brown fox jumps over the lazy dog.") : own
        if line.contains(where: { !$0.isWhitespace && $0.unicodeScalars.allSatisfy(set.contains) }) {
            for size in [12, 16, 20, 28, 40, 60] as [CGFloat] { note("\(Int(size))"); add(line, size) }
        }
        let signs = Self.signs(set)
        note(signs.count < Self.mostSigns ? text("All characters") : text("The first %@ characters", Self.mostSigns.formatted()))
        add(signs.joined(separator: " "), 28)
        for key in [kCTFontVersionNameKey, kCTFontDesignerNameKey, kCTFontManufacturerNameKey, kCTFontCopyrightNameKey, kCTFontLicenseNameKey] as [CFString] {
            if let told = Self.name(font, key) { note(String(told.prefix(600))) }
        }
        sheet.textStorage?.setAttributedString(page)
        window?.subtitle = [Self.name(font, kCTFontFullNameKey), text("%@ glyphs", CTFontGetGlyphCount(font).formatted())].compactMap(\.self).joined(separator: ", ")
    }

    /// The signs of a font in the order of Unicode, without the invisible ones.
    static func signs(_ set: CharacterSet) -> [String] {
        var result: [String] = []
        for plane in 0...16 as ClosedRange<UInt8> where set.hasMember(inPlane: plane) {
            let start = UInt32(plane) << 16
            for code in start...(start + 0xFFFF) {
                guard let sign = Unicode.Scalar(code), code > 32, set.contains(sign) else { continue }
                switch sign.properties.generalCategory {
                case .control, .format, .surrogate, .unassigned, .spaceSeparator, .lineSeparator, .paragraphSeparator, .nonspacingMark, .enclosingMark, .spacingMark: continue
                default: result.append(String(sign))
                }
                if result.count == mostSigns { return result }
            }
        }
        return result
    }

    // MARK: Installing

    /// Whether every program can use this font already.
    var isInstalled: Bool {
        if FileManager.default.fileExists(atPath: FontWindows.folder.appending(path: url.lastPathComponent).path(percentEncoded: false)) { return true }
        let known = Set(CTFontManagerCopyAvailablePostScriptNames() as? [String] ?? [])
        return styles.allSatisfy { (CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String).map(known.contains) == true }
    }

    @objc private func showState() {
        let isInstalled = isInstalled
        install.title = isInstalled ? text("Installed") : text("Install")
        install.isEnabled = !isInstalled
        install.toolTip = text("Copies the font into the font folder of your account. You can undo that like any other copy.")
    }

    @objc private func installFont(_ sender: Any?) { Task { await installNow() } }
    func installNow() async {
        let folder = FontWindows.folder
        install.isEnabled = false
        _ = await Background.run { try? FileOperations.makeFolder(folder) }
        _ = await FileChanges.shared.transfer([url], to: folder, move: false, window: window)
        showState()
    }
}
