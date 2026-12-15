import Foundation
import SQLite3

/// A private database per local inbox. All writes use one transaction, including
/// the incremental sync cursor, so an interrupted import can always be replayed.
package final class Persistence {
    package let url: URL
    private let legacy: URL
    private var previous: [String: Item] = [:]

    package init(url: URL) {
        let base = url.deletingPathExtension()
        self.url = base.appendingPathExtension("sqlite")
        legacy = base.appendingPathExtension("json")
    }

    package func load() throws -> Inbox {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            let db = try Database(url)
            guard let packed = try db.query("SELECT data FROM state WHERE id=1").first else {
                throw Problem("Missing database state. Restore your inbox backup.")
            }
            var state = try JSONDecoder().decode(Inbox.self, from: packed)
            state.items = try db.query("SELECT data FROM threads ORDER BY rowid").map {
                try JSONDecoder().decode(Item.self, from: $0)
            }
            previous = try index(state.items)
            return state
        }
        if fm.fileExists(atPath: legacy.path) {
            let decoded = try JSONDecoder().decode(Inbox.self, from: Data(contentsOf: legacy))
            try save(decoded)
            // Keep the old inbox intact as a backup, even if renaming it fails.
            let backup = legacy.deletingPathExtension().appendingPathExtension("pre-sqlite.json")
            if !fm.fileExists(atPath: backup.path) { try? fm.moveItem(at: legacy, to: backup) }
            return decoded
        }
        var state = Inbox()
        state.items = Samples.make()
        return state
    }

    private func index(_ items: [Item]) throws -> [String: Item] {
        var result: [String: Item] = [:]
        for item in items {
            guard result.updateValue(item, forKey: item.id) == nil else { throw Problem("Duplicate inbox ID.") }
        }
        return result
    }

    package func save(_ state: Inbox) throws {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fresh = !fm.fileExists(atPath: url.path)
        let target = fresh ? folder.appendingPathComponent(".inbox-\(UUID().uuidString)") : url
        defer { if fresh { try? fm.removeItem(at: target) } }
        if fresh && !fm.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600]) {
            throw Problem("Couldn’t initialize a private database.")
        }
        let current = try index(state.items)
        let db = try Database(target)
        try db.write("PRAGMA secure_delete=ON")
        try db.write("BEGIN IMMEDIATE")
        do {
            if fresh {
                try db.write("CREATE TABLE state(id INTEGER PRIMARY KEY, data BLOB NOT NULL)")
                try db.write("CREATE TABLE threads(id TEXT PRIMARY KEY, data BLOB NOT NULL)")
                try db.write("CREATE VIRTUAL TABLE search USING fts5(id UNINDEXED, words)")
                try db.write("PRAGMA user_version=1")
            }
            var meta = state
            meta.items = []
            try db.write("INSERT OR REPLACE INTO state VALUES(1,?)", blob: JSONEncoder().encode(meta))
            for id in previous.keys where current[id] == nil {
                try db.write("DELETE FROM threads WHERE id=?", [id])
                try db.write("DELETE FROM search WHERE id=?", [id])
            }
            for item in state.items where fresh || previous[item.id] != item {
                try db.write(
                    "INSERT INTO threads VALUES(?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data",
                    [item.id], blob: JSONEncoder().encode(item))
                if !fresh && previous[item.id] != nil {
                    try db.write("DELETE FROM search WHERE id=?", [item.id])
                }
                try db.write("INSERT INTO search(id,words) VALUES(?,?)", [item.id, item.searchText])
            }
            try db.write("COMMIT")
        } catch {
            try? db.write("ROLLBACK")
            throw error
        }
        if fresh { try fm.moveItem(at: target, to: url) }
        previous = current
    }

    package func search(_ text: String) throws -> Set<String> {
        let tokens = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard !tokens.isEmpty else { return [] }
        let query = tokens.prefix(32).map { "\"\($0)\"*" }.joined(separator: " AND ")
        let rows = try Database(url).query("SELECT id FROM search WHERE search MATCH ?", [query])
        return Set(rows.map { String(decoding: $0, as: UTF8.self) })
    }
}

private final class Database {
    private let handle: OpaquePointer
    init(_ url: URL) throws {
        var connection: OpaquePointer?
        guard let base = realpath(url.deletingLastPathComponent().path, nil) else {
            throw Problem("Missing inbox directory.")
        }
        defer { free(base) }
        let real = String(cString: base) + "/" + url.lastPathComponent
        let result = sqlite3_open_v2(real, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil)
        guard result == SQLITE_OK, let connection else {
            let message = String(cString: sqlite3_errmsg(connection))
            sqlite3_close(connection)
            throw Problem("Couldn’t open the inbox database. \(message) \(result)")
        }
        handle = connection
        sqlite3_busy_timeout(handle, 1500)
    }
    deinit { sqlite3_close(handle) }

    private var failure: Problem { Problem("Inbox database error. " + String(cString: sqlite3_errmsg(handle))) }

    func write(_ sql: String, _ values: [String] = [], blob: Data? = nil) throws {
        _ = try query(sql, values, blob: blob)
    }
    func query(_ sql: String, _ values: [String] = [], blob: Data? = nil) throws -> [Data] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw failure }
        defer { sqlite3_finalize(statement) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            guard sqlite3_bind_text(statement, Int32(index + 1), value, -1, copy) == SQLITE_OK else { throw failure }
        }
        if let blob {
            let code = blob.withUnsafeBytes {
                sqlite3_bind_blob(statement, Int32(values.count + 1), $0.baseAddress, Int32($0.count), copy)
            }
            guard code == SQLITE_OK else { throw failure }
        }
        var result = [Data]()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return result
            case SQLITE_ROW:
                if let bytes = sqlite3_column_blob(statement, 0) {
                    result.append(Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0))))
                }
            default: throw failure
            }
        }
    }
}
