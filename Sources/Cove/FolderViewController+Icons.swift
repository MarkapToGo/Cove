import AppKit
import CoveCore

/// The icon view's side of the folder: showing items, arrow keys, typing a name, and drops.
extension FolderViewController: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func setUpIcons() {
        icons.collectionViewLayout = iconLayout
        icons.register(IconItem.self, forItemWithIdentifier: IconItem.id)
        icons.dataSource = self
        icons.delegate = self
        icons.isSelectable = true
        icons.allowsMultipleSelection = true
        icons.allowsEmptySelection = true
        icons.backgroundColors = [.clear]
        icons.setAccessibilityLabel(text("Files"))
        icons.registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        icons.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        icons.setDraggingSourceOperationMask([.copy, .move, .generic, .delete], forLocal: false)
        icons.onKey = { [weak self] in self?.handleIconKey($0) ?? false }
        icons.onDoubleClick = { [weak self] index in
            guard let self, iconNodes.indices.contains(index) else { return }
            open([iconNodes[index]], inTabs: NSApp.currentEvent?.modifierFlags.contains(.command) == true)
        }
    }

    // MARK: Items

    func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { iconNodes.count }

    func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let item = view.makeItem(withIdentifier: IconItem.id, for: path)
        if let file = iconNodes[path.item].item { (item as? IconItem)?.show(file, metrics: iconLayout.metrics, paleness: paleness(file), tags: tags(of: file)); (item as? IconItem)?.mark = mark(of: file) }
        return item
    }

    func collectionView(_ view: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) { selectionChanged() }
    func collectionView(_ view: NSCollectionView, didDeselectItemsAt paths: Set<IndexPath>) { selectionChanged() }

    // MARK: Keys

    private func handleIconKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        guard flags.isDisjoint(with: [.command, .control, .option]) else { return false }
        // A space may be part of the name being typed.
        if event.keyCode != 49 || !typing.isTyping(), handleKey(event) { return true }
        let directions: [UInt16: IconGrid.Direction] = [123: .left, 124: .right, 125: .down, 126: .up]
        if let direction = directions[event.keyCode] {
            moveSelection(direction, extending: flags.contains(.shift))
            return true
        }
        switch event.keyCode {
        case 115: icons.scroll(.zero); return true
        case 119: icons.scroll(NSPoint(x: 0, y: icons.bounds.height)); return true
        case 116: icons.enclosingScrollView?.pageUp(nil); return true
        case 121: icons.enclosingScrollView?.pageDown(nil); return true
        default: break
        }
        guard let letters = event.characters, let first = letters.unicodeScalars.first,
              !CharacterSet.controlCharacters.contains(first), !(0xF700...0xF8FF).contains(first.value) else { return false }
        if let index = typing.type(letters, in: iconNodes.map { $0.item?.name ?? "" }) { selectIcons([index], leadingTo: index) }
        return true
    }

    private func moveSelection(_ direction: IconGrid.Direction, extending: Bool) {
        guard !iconNodes.isEmpty else { return }
        let selected = icons.selectionIndexPaths.map(\.item)
        guard let lowest = selected.min(), let highest = selected.max() else {
            let start = direction == .up || direction == .left ? iconNodes.count - 1 : 0
            iconAnchor = start
            selectIcons([start], leadingTo: start)
            return
        }
        // The mouse may have changed the selection since the last key.
        let isKnown = iconLead.map(selected.contains) == true && iconAnchor.map(selected.contains) == true
        let from = isKnown ? iconLead! : direction == .up || direction == .left ? lowest : highest
        if !isKnown { iconAnchor = direction == .up || direction == .left ? highest : lowest }
        let next = iconLayout.grid.next(from: from, direction)
        if extending, let anchor = iconAnchor {
            selectIcons(IndexSet(min(anchor, next)...max(anchor, next)), leadingTo: next)
        } else {
            iconAnchor = next
            selectIcons([next], leadingTo: next)
        }
    }

    private func selectIcons(_ indexes: IndexSet, leadingTo lead: Int) {
        if indexes.count == 1 { iconAnchor = lead }
        iconLead = lead
        icons.selectionIndexPaths = Set(indexes.map { IndexPath(item: $0, section: 0) })
        icons.scrollToVisible(iconLayout.grid.frame(lead).insetBy(dx: 0, dy: -IconGrid.margin))
        selectionChanged()
    }

    // MARK: Drag and drop

    func collectionView(_ view: NSCollectionView, pasteboardWriterForItemAt path: IndexPath) -> (any NSPasteboardWriting)? {
        iconNodes.indices.contains(path.item) ? iconNodes[path.item].url as NSURL : nil
    }

    func collectionView(_ view: NSCollectionView, draggingSession session: NSDraggingSession, willBeginAt point: NSPoint, forItemsAt paths: Set<IndexPath>) {
        draggedURLs = paths.compactMap { iconNodes.indices.contains($0.item) ? iconNodes[$0.item].url : nil }
    }

    func collectionView(_ view: NSCollectionView, draggingSession session: NSDraggingSession, endedAt point: NSPoint, dragOperation operation: NSDragOperation) {
        dragEnded(operation)
    }

    private func iconDropFolder(at path: IndexPath, _ operation: NSCollectionView.DropOperation) -> Node {
        guard operation == .on, iconNodes.indices.contains(path.item), iconNodes[path.item].item?.isFolder == true else { return root }
        return iconNodes[path.item]
    }

    func collectionView(
        _ view: NSCollectionView, validateDrop info: any NSDraggingInfo,
        proposedIndexPath path: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
        dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>
    ) -> NSDragOperation {
        let folder = iconDropFolder(at: path.pointee as IndexPath, dropOperation.pointee)
        // Anywhere but on a folder means the folder that is being shown.
        if folder === root { dropOperation.pointee = .before }
        return dropRules.operation(for: info, into: folder.url)
    }

    func collectionView(_ view: NSCollectionView, acceptDrop info: any NSDraggingInfo, indexPath path: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        accept(info, into: iconDropFolder(at: path, dropOperation).url)
    }
}
