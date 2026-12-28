import Foundation
import SQLite3

/// 所有调用由 HistoryService 的串行队列调度。记录使用未加密的二进制属性列表。
final class HistoryStore {
    private let connection: OpaquePointer

    static func local() throws -> HistoryStore {
        let fm = FileManager.default
        let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                 appropriateFor: nil, create: true)
        let folder = support.appendingPathComponent("iblank", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent("history.sqlite3")
        return try HistoryStore(path: file.path)
    }

    init(path: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let db else {
            sqlite3_close(db)
            throw ClipError.storage
        }
        connection = db
        sqlite3_busy_timeout(db, 1500)
        try sql("""
            PRAGMA auto_vacuum = INCREMENTAL;
            PRAGMA journal_mode = WAL;
            PRAGMA secure_delete = ON;
            PRAGMA synchronous = NORMAL;
            CREATE TABLE IF NOT EXISTS clips (
                id BLOB PRIMARY KEY NOT NULL, copied REAL NOT NULL, kind TEXT NOT NULL,
                label BLOB NOT NULL, payload BLOB NOT NULL
            );
            CREATE INDEX IF NOT EXISTS clips_by_date ON clips(copied DESC);
            """)
    }

    deinit { sqlite3_close(connection) }

    private func sql(_ command: String) throws {
        guard sqlite3_exec(connection, command, nil, nil, nil) == SQLITE_OK else { throw ClipError.storage }
    }
    private func statement<T>(_ query: String, body: (OpaquePointer) throws -> T) throws -> T {
        var handle: OpaquePointer?
        guard sqlite3_prepare_v2(connection, query, -1, &handle, nil) == SQLITE_OK, let handle
        else { throw ClipError.storage }
        defer { sqlite3_finalize(handle) }
        return try body(handle)
    }
    private func bind(_ data: Data, to s: OpaquePointer, at index: Int32) throws {
        let result = data.withUnsafeBytes { bytes in
            sqlite3_bind_blob64(s, index, bytes.baseAddress, UInt64(bytes.count),
                                unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        guard result == SQLITE_OK else { throw ClipError.storage }
    }
    private func blob(_ s: OpaquePointer, _ index: Int32) throws -> Data {
        guard let data = sqlite3_column_blob(s, index) else { throw ClipError.storage }
        return Data(bytes: data, count: Int(sqlite3_column_bytes(s, index)))
    }
    private func finish(_ s: OpaquePointer) throws {
        guard sqlite3_step(s) == SQLITE_DONE else { throw ClipError.storage }
    }

    @discardableResult func record(_ item: ClipboardItem, at date: Date) throws -> Data {
        let id = item.contentID
        let time = date.timeIntervalSince1970
        try statement("UPDATE clips SET copied=? WHERE id=?") { s in
            sqlite3_bind_double(s, 1, time)
            try bind(id, to: s, at: 2)
            try finish(s)
        }
        if sqlite3_changes(connection) == 0 {
            try statement("INSERT INTO clips(id,copied,kind,label,payload) VALUES (?,?,?,?,?)") { s in
                try bind(id, to: s, at: 1)
                sqlite3_bind_double(s, 2, time)
                sqlite3_bind_text(s, 3, item.kind.rawValue, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                try bind(PropertyListEncoder().encode(item.label()), to: s, at: 4)
                try bind(PropertyListEncoder().encode(item), to: s, at: 5)
                try finish(s)
            }
        }
        return id
    }

    static func cutoff(_ date: Date, days: Int) -> Double {
        date.timeIntervalSince1970 - Double(max(days, 1)) * 86400
    }

    func list(query: String, limit: Int = 80, offset: Int = 0, days: Int,
              now: Date = Date(), cancelled: () -> Bool = { false }) throws -> [ClipSummary] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return try statement("SELECT id,copied,kind,label FROM clips WHERE copied>? ORDER BY copied DESC, rowid DESC") { s in
            sqlite3_bind_double(s, 1, Self.cutoff(now, days: days))
            var remaining = offset
            var result: [ClipSummary] = []
            while result.count < limit, !cancelled() {
                let status = sqlite3_step(s)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW, let raw = sqlite3_column_text(s, 2),
                      let kind = ClipKind(rawValue: String(cString: raw)) else { throw ClipError.storage }
                if term.isEmpty, remaining > 0 { remaining -= 1; continue }
                try autoreleasepool {
                    let id = try blob(s, 0)
                    let label = try PropertyListDecoder().decode(ClipLabel.self, from: blob(s, 3))
                    guard term.isEmpty || kind.rawValue.localizedCaseInsensitiveContains(term)
                        || label.search.localizedCaseInsensitiveContains(term) else { return }
                    if remaining > 0 { remaining -= 1; return }
                    result.append(ClipSummary(id: id, kind: kind, title: label.title,
                                            copied: Date(timeIntervalSince1970: sqlite3_column_double(s, 1)),
                                            thumbnail: label.thumbnail))
                }
            }
            return result
        }
    }

    func load(id: Data, days: Int, now: Date = Date()) throws -> ClipboardItem {
        try statement("SELECT payload FROM clips WHERE id=? AND copied>?") { s in
            try bind(id, to: s, at: 1)
            sqlite3_bind_double(s, 2, Self.cutoff(now, days: days))
            let result = sqlite3_step(s)
            guard result == SQLITE_ROW else { throw result == SQLITE_DONE ? ClipError.expired : ClipError.storage }
            return try PropertyListDecoder().decode(ClipboardItem.self, from: blob(s, 0))
        }
    }

    func remove(id: Data) throws {
        try statement("DELETE FROM clips WHERE id=?") { s in
            try bind(id, to: s, at: 1)
            try finish(s)
        }
    }
    func clear() throws {
        try sql("DELETE FROM clips")
        reclaim()
    }

    @discardableResult func clean(days: Int, now: Date = Date()) throws -> Int {
        try statement("DELETE FROM clips WHERE copied<=?") { s in
            sqlite3_bind_double(s, 1, Self.cutoff(now, days: days))
            try finish(s)
        }
        let count = Int(sqlite3_changes(connection))
        if count > 0 { reclaim() }
        return count
    }

    private func reclaim() {
        try? sql("PRAGMA incremental_vacuum; PRAGMA wal_checkpoint(TRUNCATE);")
    }
}
