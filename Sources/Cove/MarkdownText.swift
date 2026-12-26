import AppKit
import CoveCore

/// Turns Markdown into formatted text for a plain text view. Nothing in a file can run or load anything from the internet.
enum MarkdownText {
    /// The slow part. Safe away from the main thread.
    nonisolated static func parse(_ text: String) -> AttributedString {
        // The lines between "---" at the very top are settings for other programs.
        var body = text
        if text.hasPrefix("---\n"), let end = text.range(of: "\n---\n", range: text.index(text.startIndex, offsetBy: 3)..<text.endIndex) { body = String(text[end.upperBound...]) }
        return (try? AttributedString(markdown: body, options: .init(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible))) ?? AttributedString(body)
    }

    static func render(_ parsed: AttributedString, from file: URL, size: CGFloat = 14) -> NSAttributedString {
        let result = NSMutableAttributedString()
        var block: PresentationIntent?, isFirst = true, table: (id: Int, table: NSTextTable)?, cell: (id: Int, style: NSMutableParagraphStyle)?, seenItems = Set<Int>()

        for run in parsed.runs {
            let intent = run.presentationIntent, parts = intent?.components ?? []
            var piece = String(parsed[run.range].characters)
            let look = Look(parts, size)
            let isNew = isFirst || intent != block
            if isNew, !isFirst { result.append(NSAttributedString(string: "\n", attributes: result.length > 0 ? result.attributes(at: result.length - 1, effectiveRange: nil) : [:])) }
            block = intent
            isFirst = false

            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: look.isQuote ? NSColor.secondaryLabelColor : .labelColor]
            let style = look.style
            if let place = look.cell {
                if table?.id != place.table {
                    let new = NSTextTable()
                    new.numberOfColumns = place.columns
                    new.collapsesBorders = true
                    table = (place.table, new)
                }
                if let known = cell, known.id == place.id { attributes[.paragraphStyle] = known.style }
                else if let table {
                    let box = NSTextTableBlock(table: table.table, startingRow: place.row, rowSpan: 1, startingColumn: place.column, columnSpan: 1)
                    box.setBorderColor(.separatorColor)
                    box.setWidth(1, type: .absoluteValueType, for: .border)
                    box.setWidth(6, type: .absoluteValueType, for: .padding)
                    if place.isHeader { box.backgroundColor = .quaternarySystemFill }
                    style.textBlocks = [box]
                    style.alignment = place.alignment
                    style.paragraphSpacing = 0
                    cell = (place.id, style)
                    attributes[.paragraphStyle] = style
                }
            } else { attributes[.paragraphStyle] = style }

            // Marks in front of list items, only on the first line of each.
            if isNew, let item = look.item, seenItems.insert(item.id).inserted {
                var mark = item.mark
                if piece.hasPrefix("[ ] ") { mark = "☐"; piece.removeFirst(4) }
                else if piece.lowercased().hasPrefix("[x] ") { mark = "☑"; piece.removeFirst(4) }
                attributes[.font] = look.font
                result.append(NSAttributedString(string: "\(mark)\t", attributes: attributes))
            }

            var font = look.font
            let inline = run.inlinePresentationIntent ?? []
            if inline.contains(.code) {
                font = .monospacedSystemFont(ofSize: font.pointSize * 0.92, weight: .regular)
                attributes[.backgroundColor] = NSColor.quaternarySystemFill
            }
            var traits: NSFontTraitMask = []
            if inline.contains(.stronglyEmphasized) { traits.insert(.boldFontMask) }
            if inline.contains(.emphasized) { traits.insert(.italicFontMask) }
            if !traits.isEmpty { font = NSFontManager.shared.convert(font, toHaveTrait: traits) }
            if inline.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if inline.contains(.softBreak) { piece = " " }
            if inline.contains(.lineBreak) { piece = "\u{2028}" }
            attributes[.font] = font
            if let link = run.link { attributes[.link] = target(link, from: file) }

            if look.isLine {
                let line = NSTextBlock()
                line.setContentWidth(100, type: .percentageValueType)
                line.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
                line.setBorderColor(.separatorColor)
                style.textBlocks = [line]
                attributes[.font] = NSFont.systemFont(ofSize: 4)
                piece = " "
            }
            if look.isCode {
                attributes[.font] = NSFont.monospacedSystemFont(ofSize: size * 0.9, weight: .regular)
                if piece.hasSuffix("\n") { piece.removeLast() }
                // One paragraph, so that the box around it has no gaps.
                piece = piece.replacingOccurrences(of: "\n", with: "\u{2028}")
            }
            if let picture = run.imageURL {
                let url = target(picture, from: file)
                if url.isFileURL, let image = NSImage(contentsOf: url), image.size.width > 0 {
                    let attachment = NSTextAttachment(), width = min(image.size.width, 560)
                    attachment.image = image
                    attachment.bounds = NSRect(x: 0, y: 0, width: width, height: image.size.height * width / image.size.width)
                    let shown = NSMutableAttributedString(attachment: attachment)
                    shown.addAttributes(attributes, range: NSRange(location: 0, length: shown.length))
                    result.append(shown)
                    continue
                }
                // Pictures from the internet are only a link, so no one learns that the file was opened.
                attributes[.link] = url
                if piece.isEmpty { piece = url.lastPathComponent }
            }
            let part = NSMutableAttributedString(string: piece, attributes: attributes)
            if look.isCode, CodeInk.isOn, let language = look.language.flatMap(CodeLanguage.named) {
                for token in language.tokens(in: piece.replacingOccurrences(of: "\u{2028}", with: "\n")) { part.addAttribute(.foregroundColor, value: CodeInk.color(token.part), range: token.range) }
            }
            result.append(part)
        }
        return result
    }

    private static func target(_ link: URL, from file: URL) -> URL {
        guard link.scheme == nil else { return link }
        let path = link.path(percentEncoded: false)
        if path.isEmpty { return link }
        return (path.hasPrefix("/") ? URL(filePath: path) : file.deletingLastPathComponent().appending(path: path)).standardized
    }

    /// How one block looks: a heading, a list item, a quote, code or a table cell.
    private struct Look {
        struct Cell { var id = 0, table = 0, columns = 1, row = 0, column = 0, isHeader = false, alignment = NSTextAlignment.natural }
        var font: NSFont, isQuote = false, isCode = false, isLine = false
        let style = NSMutableParagraphStyle()
        var item: (id: Int, mark: String)?, cell: Cell?
        /// The name after the three marks above a code block.
        var language: String?

        init(_ parts: [PresentationIntent.IntentType], _ size: CGFloat) {
            font = .systemFont(ofSize: size)
            style.lineSpacing = 3
            style.paragraphSpacing = size * 0.7
            var depth = 0, place = Cell(), number: (id: Int, ordinal: Int)?, isInTable = false
            for part in parts {
                switch part.kind {
                case .header(let level):
                    font = .systemFont(ofSize: size * [2, 1.55, 1.25, 1.1, 1, 0.95][min(max(level, 1), 6) - 1], weight: level < 3 ? .bold : .semibold)
                    style.paragraphSpacingBefore = level < 3 ? size : size * 0.5
                case .listItem(let ordinal): if number == nil { number = (part.identity, ordinal) }
                case .orderedList:
                    if let number, item == nil { item = (number.id, "\(number.ordinal).") }
                    depth += 1
                case .unorderedList:
                    if let number, item == nil { item = (number.id, "•") }
                    depth += 1
                case .blockQuote:
                    isQuote = true
                    let bar = NSTextBlock()
                    bar.setContentWidth(100, type: .percentageValueType)
                    bar.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
                    bar.setWidth(6, type: .absoluteValueType, for: .margin, edge: .minY)
                    bar.setWidth(10, type: .absoluteValueType, for: .margin, edge: .maxY)
                    bar.setWidth(12, type: .absoluteValueType, for: .padding, edge: .minX)
                    bar.setBorderColor(.tertiaryLabelColor)
                    style.textBlocks.insert(bar, at: 0)
                case .codeBlock(let name):
                    isCode = true
                    language = name
                    let box = NSTextBlock()
                    box.setContentWidth(100, type: .percentageValueType)
                    box.setWidth(10, type: .absoluteValueType, for: .padding)
                    box.setWidth(8, type: .absoluteValueType, for: .margin, edge: .maxY)
                    box.backgroundColor = .quaternarySystemFill
                    style.textBlocks = [box]
                case .thematicBreak: isLine = true
                case .table(let columns):
                    isInTable = true
                    place.table = part.identity
                    place.columns = max(1, columns.count)
                    if columns.indices.contains(place.column) {
                        switch columns[place.column].alignment {
                        case .center: place.alignment = .center
                        case .right: place.alignment = .right
                        default: place.alignment = .left
                        }
                    }
                case .tableHeaderRow: place.isHeader = true
                case .tableRow(let row): place.row = row
                case .tableCell(let column): (place.id, place.column) = (part.identity, column)
                default: break
                }
            }
            if isInTable {
                cell = place
                if place.isHeader { font = .systemFont(ofSize: size, weight: .semibold) }
            }
            if depth > 0 {
                let indent = CGFloat(depth) * 24
                style.firstLineHeadIndent = indent - 18
                style.headIndent = indent
                style.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
                style.paragraphSpacing = size * 0.3
            }
        }
    }
}
