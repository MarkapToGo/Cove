import AppKit
import AVKit

/// One photo or video, as large as the window allows. Arrow keys go on, two fingers zoom, Escape leads back.
final class PhotoViewer: NSViewController {
    var onClose: (() -> Void)?
    var onMove: ((Int) -> Void)?
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?

    /// Takes the keys.
    final class Stage: NSScrollView {
        var onKey: ((NSEvent) -> Bool)?
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) { if onKey?(event) != true { super.keyDown(with: event) } }
        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            guard event.clickCount == 2, let documentView else { return }
            // A double-click zooms in on that spot, and out again.
            animator().setMagnification(magnification > 1.01 ? 1 : 2.5, centeredAt: documentView.convert(event.locationInWindow, from: nil))
        }
        /// Swiping sideways only moves an enlarged photo.
        override func scrollWheel(with event: NSEvent) { if magnification > 1.01 || event.modifierFlags.contains(.command) { super.scrollWheel(with: event) } }
    }

    let stage = Stage()
    let image = NSImageView()
    private let player = AVPlayerView()
    private let titleLabel = NSTextField(labelWithString: "")
    let facts = NSTextField(wrappingLabelWithString: "")
    private let factsPlate = NSVisualEffectView()
    private let source: any PhotoSource
    private(set) var photo: Photo?
    private var cancel: (() -> Void)?

    init(_ source: any PhotoSource) {
        self.source = source
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func button(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: text(label))!, target: self, action: action)
        button.isBordered = false
        button.symbolConfiguration = .init(pointSize: 14, weight: .medium)
        button.toolTip = text(label)
        button.widthAnchor.constraint(equalToConstant: 28).isActive = true
        button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return button
    }

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        // Photos look best on dark, whatever the rest of the app looks like.
        view.appearance = NSAppearance(named: .darkAqua)
        view.layer?.backgroundColor = NSColor(white: 0.09, alpha: 1).cgColor
        image.imageScaling = .scaleProportionallyUpOrDown
        image.autoresizingMask = [.width, .height]
        stage.documentView = image
        stage.drawsBackground = false
        stage.allowsMagnification = true
        stage.minMagnification = 1
        stage.maxMagnification = 10
        stage.automaticallyAdjustsContentInsets = false
        stage.onKey = { [weak self] in self?.handle($0) ?? false }
        player.controlsStyle = .floating
        player.isHidden = true
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        titleLabel.setContentHuggingPriority(.init(1), for: .horizontal)
        facts.font = .systemFont(ofSize: 12)
        facts.isSelectable = true
        factsPlate.material = .hudWindow
        factsPlate.wantsLayer = true
        factsPlate.layer?.cornerRadius = 10
        factsPlate.isHidden = true
        facts.translatesAutoresizingMaskIntoConstraints = false
        factsPlate.addSubview(facts)

        let bar = NSStackView(views: [
            button("square.grid.3x3", "Back to all photos", #selector(close(_:))), button("chevron.left", "Previous", #selector(previous(_:))), button("chevron.right", "Next", #selector(next(_:))),
            titleLabel, button("doc.on.doc", "Copy", #selector(copyPhoto(_:))), button("square.and.arrow.down", "Save a Copy…", #selector(savePhoto(_:))), button("info.circle", "Info", #selector(toggleFacts(_:))),
        ])
        bar.spacing = 6
        for part in [stage, player, bar, factsPlate] as [NSView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        for part in [stage, player] as [NSView] {
            NSLayoutConstraint.activate([
                part.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 6), part.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                part.leadingAnchor.constraint(equalTo: view.leadingAnchor), part.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6), bar.heightAnchor.constraint(equalToConstant: 28),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12), bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            factsPlate.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 14), factsPlate.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            factsPlate.widthAnchor.constraint(lessThanOrEqualToConstant: 280),
            facts.topAnchor.constraint(equalTo: factsPlate.topAnchor, constant: 12), facts.bottomAnchor.constraint(equalTo: factsPlate.bottomAnchor, constant: -12),
            facts.leadingAnchor.constraint(equalTo: factsPlate.leadingAnchor, constant: 14), facts.trailingAnchor.constraint(equalTo: factsPlate.trailingAnchor, constant: -14),
        ])
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if stage.magnification <= 1.01 { image.frame = NSRect(origin: .zero, size: stage.contentSize) }
    }

    func show(_ photo: Photo) {
        loadViewIfNeeded()
        cancel?()
        player.player?.pause()
        player.player = nil
        self.photo = photo
        stage.magnification = 1
        view.layoutSubtreeIfNeeded()
        image.frame = NSRect(origin: .zero, size: stage.contentSize)
        image.image = nil
        player.isHidden = true
        titleLabel.stringValue = photo.date?.formatted(date: .long, time: .shortened) ?? ""
        // Sharp enough to zoom in a good deal.
        let side = max(stage.contentSize.width, stage.contentSize.height, 600) * (view.window?.backingScaleFactor ?? 2)
        cancel = source.picture(of: photo, side: min(side * 2, 6000), fills: false) { [weak self] picture in
            if self?.photo == photo { self?.image.image = picture }
        }
        if photo.isVideo {
            Task {
                guard let item = await source.video(of: photo), self.photo == photo, !view.isHidden else { return }
                player.player = AVPlayer(playerItem: item)
                player.isHidden = false
                player.player?.play()
            }
        }
        loadFacts()
    }

    func stop() {
        guard isViewLoaded else { return }
        cancel?()
        cancel = nil
        player.player?.pause()
        player.player = nil
        photo = nil
        image.image = nil
    }

    private func loadFacts() {
        guard !factsPlate.isHidden, let photo else { return }
        facts.stringValue = ""
        Task {
            let found = await source.facts(of: photo)
            if self.photo == photo { facts.stringValue = ([found.name] + found.lines).filter { !$0.isEmpty }.joined(separator: "\n") }
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 123: onMove?(-1)
        case 124: onMove?(1)
        case 53, 49: onClose?()
        case 34: toggleFacts(nil)
        default: return false
        }
        return true
    }

    @objc private func close(_ sender: Any?) { onClose?() }
    @objc private func previous(_ sender: Any?) { onMove?(-1) }
    @objc private func next(_ sender: Any?) { onMove?(1) }
    @objc private func copyPhoto(_ sender: Any?) { onCopy?() }
    @objc private func savePhoto(_ sender: Any?) { onSave?() }
    @objc func toggleFacts(_ sender: Any?) { factsPlate.isHidden.toggle(); loadFacts() }
}
