import Foundation
import SQLite3
import Testing
@testable import CoveCore

struct DatabaseTests {
    private func with(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "CoveDB ü?#%-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }
    private func run(_ url: URL, _ commands: String) -> OpaquePointer? {
        var handle: OpaquePointer?
        #expect(sqlite3_open(url.path(percentEncoded: false), &handle) == SQLITE_OK)
        #expect(sqlite3_exec(handle, commands, nil, nil, nil) == SQLITE_OK, "\(String(cString: sqlite3_errmsg(handle)))")
        return handle
    }
    private let sample = "CREATE TABLE \"my \"\"table\"\"\"(id INTEGER PRIMARY KEY, name TEXT, price REAL, picture BLOB); INSERT INTO \"my \"\"table\"\"\" VALUES (1,'Müller',9.5,x'0102'),(2,'100%',NULL,NULL),(3,'anna',10,NULL),(4,'Zoo',2,NULL); CREATE VIEW cheap AS SELECT name FROM \"my \"\"table\"\"\" WHERE price < 5;"

    @Test func looksInside() async throws {
        try await with { folder in
            let url = folder.appending(path: "a.db"), name = "my \"table\""
            sqlite3_close(run(url, sample))
            let before = try Data(contentsOf: url)
            #expect(Database.isDatabase(url))
            let database = Database(url)
            #expect(try await database.allTables() == [.init(name: name, isView: false, columns: ["id", "name", "price", "picture"]), .init(name: "cheap", isView: true, columns: ["name"])])
            var look = Database.Look(table: name)
            #expect(try await database.count(look) == 4)
            #expect(try await database.rows(look, from: 0, count: 2) == [[.number("1"), .text("Müller"), .number("9.5"), .data(2)], [.number("2"), .text("100%"), .nothing, .nothing]])
            look.order = "price"
            #expect(try await database.rows(look, from: 0, count: 9).map(\.[0]) == [.number("4"), .number("1"), .number("3"), .number("2")], "nothing comes last")
            look.ascending = false
            #expect(try await database.rows(look, from: 1, count: 1).map(\.[0]) == [.number("1")])
            for (search, count) in [("%", 1), ("ANN", 1), ("_", 0)] { #expect(try await database.count(.init(table: name, search: search)) == count) }
            #expect(try await database.count(.init(table: "cheap")) == 1)
            await #expect(throws: (any Error).self) { try await database.count(.init(table: "missing")) }
            let after = try Data(contentsOf: url), beside = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            #expect(after == before && beside == ["a.db"])
        }
    }

    /// What another program has written last is there too, and nothing is left behind.
    @Test func readsBesideOthers() async throws {
        try await with { folder in
            let url = folder.appending(path: "live.sqlite"), files = { try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted() }
            let other = run(url, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; CREATE TABLE t(x); INSERT INTO t VALUES (1),(2);")
            // Apple's SQLite leaves the two files where they are. Others take them away, and that must work.
            var keeps: Int32 = 0
            sqlite3_file_control(other, "main", SQLITE_FCNTL_PERSIST_WAL, &keeps)
            let before = try files()
            #expect(before == ["live.sqlite", "live.sqlite-shm", "live.sqlite-wal"])
            let database = Database(url)
            #expect(try await database.count(.init(table: "t")) == 2)
            // Neither side is in the way of the other.
            #expect(sqlite3_exec(other, "INSERT INTO t VALUES (3)", nil, nil, nil) == SQLITE_OK)
            #expect(try await database.count(.init(table: "t")) == 3)
            let after = try files()
            #expect(after == before)

            // As after a crash: the last changes stand beside the file, and nobody has it open.
            let crashed = folder.appending(path: "crash.sqlite")
            for ending in ["", "-wal"] { try FileManager.default.copyItem(atPath: url.path(percentEncoded: false) + ending, toPath: crashed.path(percentEncoded: false) + ending) }
            sqlite3_close(other)
            let now = try files()
            #expect(now == ["crash.sqlite", "crash.sqlite-wal", "live.sqlite"], "the other program could clean up: \(now)")
            let copy = Database(crashed)
            #expect(try await copy.count(.init(table: "t")) == 3)
            let end = try files()
            #expect(end == now)

            // Closed properly, but still of the kind that wants a second file. And one that another program is writing to right now.
            let closed = Database(url)
            #expect(try await closed.count(.init(table: "t")) == 3)
            let plain = folder.appending(path: "plain.db"), writer = run(plain, "CREATE TABLE t(x); INSERT INTO t VALUES (1);")
            let reader = Database(plain)
            #expect(try await reader.count(.init(table: "t")) == 1)
            #expect(sqlite3_exec(writer, "INSERT INTO t VALUES (2)", nil, nil, nil) == SQLITE_OK)
            #expect(try await reader.count(.init(table: "t")) == 2)
            sqlite3_close(writer)
            let all = try files()
            #expect(all == ["crash.sqlite", "crash.sqlite-wal", "live.sqlite", "plain.db"], "\(all)")
        }
    }

    @Test func refusesOthers() async throws {
        try await with { folder in
            let text = folder.appending(path: "Thumbs.db"), broken = folder.appending(path: "b.db")
            try Data("hello".utf8).write(to: text)
            try (Data("SQLite format 3\0".utf8) + Data(repeating: 7, count: 5000)).write(to: broken)
            #expect(!Database.isDatabase(text) && !Database.isDatabase(folder) && !Database.isDatabase(folder.appending(path: "no.db")))
            await #expect(throws: (any Error).self) { try await Database(broken).allTables() }
        }
    }

    @Test func isFast() async throws {
        try await with { folder in
            let url = folder.appending(path: "big.db")
            sqlite3_close(run(url, "CREATE TABLE t(id INTEGER PRIMARY KEY, name TEXT); WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<1000000) INSERT INTO t SELECT i, 'Eintrag '||i FROM n;"))
            let database = Database(url), clock = ContinuousClock()
            var numbers: [Int] = [], first: Database.Cell?
            let counted = try await clock.measure { numbers.append(try await database.count(.init(table: "t"))) }
            let last = try await clock.measure { numbers.append(try await database.rows(.init(table: "t"), from: 999_900, count: 200).count) }
            let found = try await clock.measure { numbers.append(try await database.count(.init(table: "t", search: "99999"))) }
            let sorted = try await clock.measure { first = try await database.rows(.init(table: "t", order: "name", ascending: false), from: 0, count: 200).first?[1] }
            #expect(numbers == [1_000_000, 100, 19] && first == .text("Eintrag 999999"))
            #expect(max(counted, last, found, sorted) < .seconds(10))
            print("TIMES 1,000,000 rows: counted \(counted), end \(last), searched \(found), sorted \(sorted)")
        }
    }
}
