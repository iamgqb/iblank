import Foundation
import CryptoKit
import SQLite3
import Security

enum HistoryKey {
    static func load(canCreate: Bool) throws -> SymmetricKey {
        let request: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.iblank.launcher.history",
            kSecAttrAccount as String: "storage-v1",
            kSecAttrSynchronizable as String: false
        ]
        var query = request
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 {
            return SymmetricKey(data: data)
        }
        guard status == errSecItemNotFound, canCreate else { throw ClipError.keychain }
        let key = SymmetricKey(size: .bits256)
        var add = request
        add[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw ClipError.keychain }
        return key
    }
}

/// 所有调用由一个串行队列调度。数据库内只在明文列保留时间、类别和带密钥的去重标识。
final class HistoryStore {
    private let connection: OpaquePointer
    private let storageKey: SymmetricKey
    private let matchKey: SymmetricKey

    static func local() throws -> HistoryStore {
        let fm = FileManager.default
        let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                 appropriateFor: nil, create: true)
        let folder = support.appendingPathComponent("iblank", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent("history.sqlite3")
        let key = try HistoryKey.load(canCreate: !fm.fileExists(atPath: file.path))
        return try HistoryStore(path: file.path, key: key)
    }

    init(path: String, key: SymmetricKey) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let db else {
            sqlite3_close(db)
            throw ClipError.storage
        }
        connection = db
        storageKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, info: Data("history".utf8), outputByteCount: 32)
        matchKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, info: Data("match".utf8), outputByteCount: 32)
        sqlite3_busy_timeout(db, 1500)
        try sql("""
            PRAGMA auto_vacuum = INCREMENTAL;
            PRAGMA journal_mode = WAL;
            PRAGMA secure_delete = ON;
            PRAGMA synchronous = NORMAL;
            CREATE TABLE IF NOT EXISTS history (
                id BLOB PRIMARY KEY NOT NULL, copied REAL NOT NULL, kind TEXT NOT NULL,
                label BLOB NOT NULL, payload BLOB NOT NULL
            );
            CREATE INDEX IF NOT EXISTS history_by_date ON history(copied DESC);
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

    private func encrypt<T: Encodable>(_ value: T, id: Data) throws -> Data {
        let data = try PropertyListEncoder().encode(value)
        guard let sealed = try AES.GCM.seal(data, using: storageKey, authenticating: id).combined
        else { throw ClipError.storage }
        return sealed
    }

    private func decrypt<T: Decodable>(_ type: T.Type, _ data: Data, id: Data) throws -> T {
        let box = try AES.GCM.SealedBox(combined: data)
        let bytes = try AES.GCM.open(box, using: storageKey, authenticating: id)
        return try PropertyListDecoder().decode(type, from: bytes)
    }

    @discardableResult func record(_ item: ClipboardItem, at date: Date) throws -> Data {
        let id = item.id(using: matchKey)
        let time = date.timeIntervalSince1970
        try statement("UPDATE history SET copied=? WHERE id=?") { s in
            sqlite3_bind_double(s, 1, time)
            try bind(id, to: s, at: 2)
            try finish(s)
        }
        if sqlite3_changes(connection) == 0 {
            try statement("INSERT INTO history(id,copied,kind,label,payload) VALUES (?,?,?,?,?)") { s in
                try bind(id, to: s, at: 1)
                sqlite3_bind_double(s, 2, time)
                sqlite3_bind_text(s, 3, item.kind.rawValue, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                try bind(encrypt(item.label(), id: id), to: s, at: 4)
                try bind(encrypt(item, id: id), to: s, at: 5)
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
        return try statement("SELECT id,copied,kind,label FROM history WHERE copied>? ORDER BY copied DESC, rowid DESC") { s in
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
                    let label = try decrypt(ClipLabel.self, blob(s, 3), id: id)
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
        try statement("SELECT payload FROM history WHERE id=? AND copied>?") { s in
            try bind(id, to: s, at: 1)
            sqlite3_bind_double(s, 2, Self.cutoff(now, days: days))
            let result = sqlite3_step(s)
            guard result == SQLITE_ROW else { throw result == SQLITE_DONE ? ClipError.expired : ClipError.storage }
            return try decrypt(ClipboardItem.self, blob(s, 0), id: id)
        }
    }

    func remove(id: Data) throws {
        try statement("DELETE FROM history WHERE id=?") { s in
            try bind(id, to: s, at: 1)
            try finish(s)
        }
    }
    func clear() throws {
        try sql("DELETE FROM history")
        reclaim()
    }
    @discardableResult func clean(days: Int, now: Date = Date()) throws -> Int {
        try statement("DELETE FROM history WHERE copied<=?") { s in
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
