import Foundation
import UniformTypeIdentifiers

/// Short names for the Kind column, where macOS says things like "Reines Textdokument" or
/// "Office Open XML word processing document". Everything else keeps the name macOS gives it.
enum KindName {
    private static let short = [
        "md": "Markdown", "markdown": "Markdown", "rtf": "RTF", "pdf": "PDF", "csv": "CSV", "tsv": "TSV",
        "docx": "Word", "doc": "Word", "xlsx": "Excel", "xls": "Excel", "pptx": "PowerPoint", "ppt": "PowerPoint",
        "odt": "OpenDocument", "ods": "OpenDocument", "odp": "OpenDocument", "pages": "Pages", "numbers": "Numbers", "key": "Keynote",
        "json": "JSON", "yaml": "YAML", "yml": "YAML", "toml": "TOML", "xml": "XML", "html": "HTML", "htm": "HTML", "css": "CSS", "sql": "SQL",
        "swift": "Swift", "py": "Python", "js": "JavaScript", "mjs": "JavaScript", "jsx": "JavaScript", "ts": "TypeScript", "tsx": "TypeScript",
        "c": "C", "h": "C", "cpp": "C++", "hpp": "C++", "m": "Objective-C", "java": "Java", "kt": "Kotlin", "rs": "Rust", "go": "Go",
        "rb": "Ruby", "php": "PHP", "sh": "Shell", "zsh": "Shell", "bash": "Shell", "psd": "Photoshop", "ai": "Illustrator",
    ]

    /// Nil if the name macOS has is fine.
    static func of(_ url: URL) -> String? {
        let ending = url.pathExtension.lowercased()
        guard !ending.isEmpty else { return nil }
        if let name = short[ending] { return name }
        guard let type = UTType(filenameExtension: ending) else { return nil }
        return type == .plainText || type == .utf8PlainText || type.identifier == "com.apple.log" ? Bundle.main.localizedString(forKey: "Text", value: "Text", table: nil) : nil
    }
}
