import Foundation
import SQLite3

/// Looks into an SQLite file. Never changes it, and leaves nothing beside it.
public actor Database {
    public struct Table: Sendable, Equatable, Identifiable {
        public let name: String, isView: Bool, columns: [String]
        public var id: String { name }
    }
    public enum Cell: Sendable, Equatable { case nothing, number(String), text(String), data(Int) }
    public struct Problem: Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }
    /// Which rows, and in which order.
    public struct Look: Sendable, Equatable {
        public var table: String, search = "", order: String?, ascending = true
        public init(table: String, search: String = "", order: String? = nil, ascending: Bool = true) { self.table = table; self.search = search; self.order = order; self.ascending = ascending }
    }

    private static let endings: Set<String> = ["sqlite", "sqlite3", "db", "db3", "s3db", "sl3", "sqlitedb"]

    /// By name and by the first bytes, as many other things are called ".db". Blocking.
    public static func isDatabase(_ url: URL) -> Bool { endings.contains(url.pathExtension.lowercased()) && TextFile.start(url, 16)?.starts(with: Data("SQLite format 3\0".utf8)) == true }

    /// What is open right now, so that it can be stopped from outside.
    private final class Line: @unchecked Sendable {
        private let lock = NSLock()
        private var handle: OpaquePointer?
        func set(_ new: OpaquePointer?) { lock.withLock { handle = new } }
        func stop() { lock.withLock { if let handle { sqlite3_interrupt(handle) } } }
    }

    private nonisolated let url: URL, line = Line()
    private var handle: OpaquePointer?
    /// A folder with a copy, where one was needed.
    private var copy: URL?
    private var tables: [Table]?

    public init(_ url: URL) { self.url = url }

    deinit { if let copy { FileOperations.discardTemporaryFolder(copy) } }

    /// Ends what is being looked for right now.
    public nonisolated func stop() { line.stop() }

    /// Has the file open only as long as it is being asked. Otherwise a program that closes it meanwhile could not clean up after itself.
    private func connected<T>(_ body: () throws -> T) throws -> T {
        try Task.checkCancellation()
        let handle = try open()
        self.handle = handle
        line.set(handle)
        defer { line.set(nil); self.handle = nil; sqlite3_close_v2(handle) }
        return try body()
    }

    private func open() throws -> OpaquePointer {
        let path = url.path(percentEncoded: false)
        func size(_ ending: String) -> Int? { (try? FileManager.default.attributesOfItem(atPath: path + ending))?[.size] as? Int }
        var place = path, options = "mode=ro", flags = SQLITE_OPEN_READONLY
        if copy == nil, (size("-journal") ?? 0) > 0 || (size("-wal") ?? 0) > 0 && size("-shm") == nil {
            // Left behind by a program that didn't get to its end. Taking the changes in would write into the folder, so that happens in a copy.
            let folder = try FileOperations.makeTemporaryFolder(), new = folder.appending(path: "copy.db").path(percentEncoded: false)
            do {
                for ending in ["", "-wal", "-journal"] where size(ending) != nil { try FileOperations.copyAside(URL(filePath: path + ending), to: URL(filePath: new + ending)) }
            } catch { FileOperations.discardTemporaryFolder(folder); throw error }
            copy = folder
        }
        if let copy {
            (place, options, flags) = (copy.appending(path: "copy.db").path(percentEncoded: false), "mode=rw", SQLITE_OPEN_READWRITE)
        } else if size("-shm") == nil, let start = TextFile.start(url, 20), start.count == 20, start.last == 2 {
            // Keeps its last changes in a second file, and reading it the usual way would create that. But nobody has it open, and everything is in the file.
            options = "immutable=1"
        }
        var handle: OpaquePointer?
        let address = "file:" + (place.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? place) + "?" + options
        guard sqlite3_open_v2(address, &handle, flags | SQLITE_OPEN_URI | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let handle else {
            defer { sqlite3_close_v2(handle) }
            throw Problem(message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "")
        }
        sqlite3_busy_timeout(handle, 2000)
        // The file may come from anywhere: nothing in it may start anything.
        sqlite3_exec(handle, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON", nil, nil, nil)
        return handle
    }

    // MARK: Asking

    private static func quoted(_ name: String) -> String { "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

    private func ask<T>(_ question: String, _ values: [String] = [], _ row: (OpaquePointer) -> T) throws -> [T] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, question, -1, &statement, nil) == SQLITE_OK, let statement else { throw Problem(message: String(cString: sqlite3_errmsg(handle))) }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() { sqlite3_bind_text(statement, Int32(index + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        var result: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: result.append(row(statement))
            case SQLITE_DONE: return result
            case SQLITE_INTERRUPT: throw CancellationError()
            default: throw Problem(message: String(cString: sqlite3_errmsg(handle)))
            }
        }
    }

    private static func text(_ statement: OpaquePointer, _ column: Int32, longest: Int = .max) -> String {
        guard let start = sqlite3_column_text(statement, column) else { return "" }
        let count = Int(sqlite3_column_bytes(statement, column))
        return String(decoding: UnsafeBufferPointer(start: start, count: min(count, longest)), as: UTF8.self)
    }

    public func allTables() throws -> [Table] {
        if let tables { return tables }
        return try connected { try findTables() }
    }

    private func findTables() throws -> [Table] {
        let names = try ask("SELECT name, type FROM sqlite_schema WHERE type IN ('table', 'view') AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' ORDER BY type, name COLLATE NOCASE") { (Self.text($0, 0), Self.text($0, 1)) }
        let found = names.map { name, type in Table(name: name, isView: type == "view", columns: (try? columns(name)) ?? []) }
        tables = found
        return found
    }

    private func columns(_ table: String) throws -> [String] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT * FROM \(Self.quoted(table)) LIMIT 0", -1, &statement, nil) == SQLITE_OK else { throw Problem(message: String(cString: sqlite3_errmsg(handle))) }
        defer { sqlite3_finalize(statement) }
        return (0..<sqlite3_column_count(statement)).map { sqlite3_column_name(statement, $0).map { String(cString: $0) } ?? "" }
    }

    private func source(_ look: Look) throws -> (String, [String]) {
        let source = " FROM " + Self.quoted(look.table)
        guard !look.search.isEmpty else { return (source, []) }
        let columns = try columns(look.table).prefix(200).map { Self.quoted($0) + " LIKE ?1 ESCAPE '\\'" }
        let wanted = ["\\", "%", "_"].reduce(look.search) { $0.replacingOccurrences(of: $1, with: "\\" + $1) }
        return (source + " WHERE " + columns.joined(separator: " OR "), ["%\(wanted)%"])
    }

    public func count(_ look: Look) throws -> Int {
        try connected {
            let (source, values) = try source(look)
            return try ask("SELECT COUNT(*)" + source, values) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
        }
    }

    /// Long texts are cut.
    public func rows(_ look: Look, from start: Int, count: Int, longest: Int = 400) throws -> [[Cell]] {
        try connected { try read(look, start, count, longest) }
    }

    private func read(_ look: Look, _ start: Int, _ count: Int, _ longest: Int) throws -> [[Cell]] {
        var (source, values) = try source(look)
        if let order = look.order { source += " ORDER BY \(Self.quoted(order)) IS NULL, \(Self.quoted(order)) COLLATE NOCASE \(look.ascending ? "ASC" : "DESC")" }
        return try ask("SELECT *" + source + " LIMIT \(count) OFFSET \(start)", values) { row in
            (0..<sqlite3_column_count(row)).map { column in
                switch sqlite3_column_type(row, column) {
                case SQLITE_NULL: .nothing
                case SQLITE_BLOB: .data(Int(sqlite3_column_bytes(row, column)))
                case SQLITE_TEXT: .text(Self.text(row, column, longest: longest))
                default: .number(Self.text(row, column))
                }
            }
        }
    }
}
