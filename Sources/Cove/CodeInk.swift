import AppKit
import CoveCore

/// The colors for code, a calm set for dark and one for light.
enum CodeInk {
    static let setting = "ColorCode"
    static var isOn: Bool { Settings.shows(setting) }
    /// Longer texts stay plain, so that typing never waits.
    static let longest = 400_000

    private static func ink(_ dark: Int, _ light: Int) -> NSColor {
        func color(_ hex: Int) -> NSColor { NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1) }
        let (dark, light) = (color(dark), color(light))
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }

    private static let comment = ink(0x8A929C, 0x5F6B76), string = ink(0xE8A07C, 0xA83A24), number = ink(0xD6C27A, 0x7A5A00)
    private static let keyword = ink(0xE58FB8, 0x9B2393), type = ink(0x7FCFC4, 0x1F6F78), key = ink(0x8CB8F0, 0x1F5FB0)

    static func color(_ part: CodeLanguage.Part) -> NSColor {
        switch part {
        case .comment: comment
        case .string: string
        case .number: number
        case .keyword: keyword
        case .type: type
        case .key: key
        }
    }

    /// Changes only what has another color now, so a key press doesn't lay out the whole text again.
    static func apply(_ tokens: [CodeLanguage.Token], to storage: NSTextStorage) {
        let all = NSRange(location: 0, length: storage.length)
        func paint(_ range: NSRange, _ color: NSColor) {
            guard range.length > 0, NSMaxRange(range) <= all.length else { return }
            var known = NSRange()
            let old = storage.attribute(.foregroundColor, at: range.location, longestEffectiveRange: &known, in: range) as? NSColor
            if old === color || old == color, known == range { return }
            storage.addAttribute(.foregroundColor, value: color, range: range)
        }
        storage.beginEditing()
        var at = 0
        for token in tokens where token.range.location >= at {
            paint(NSRange(location: at, length: token.range.location - at), .labelColor)
            paint(token.range, color(token.part))
            at = NSMaxRange(token.range)
        }
        paint(NSRange(location: at, length: max(0, all.length - at)), .labelColor)
        storage.endEditing()
    }
}
