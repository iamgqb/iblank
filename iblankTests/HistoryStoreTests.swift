import XCTest
import AppKit
import CryptoKit
import SQLite3
@testable import iblank

func stringClip(_ s: String) -> ClipboardItem {
    ClipboardItem(kind: ClipboardItem.classify(s), parts: [[NSPasteboard.PasteboardType.string.rawValue: Data(s.utf8)]])
}

final class HistoryStoreTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)
    private let day: Double = 86400
    private let key = SymmetricKey(size: .bits256)

    func testDedupMoveAndExpireFromLatestExternalCopy() throws {
        let store = try HistoryStore(path: ":memory:", key: key)
        let a = try store.record(stringClip("A"), at: base)
        let b = try store.record(stringClip("B"), at: base + day)
        XCTAssertEqual(try store.record(stringClip("A"), at: base + 2 * day), a)
        let list = try store.list(query: "", days: 12, now: base + 12 * day)
        XCTAssertEqual(list.map(\.id), [a, b])
        XCTAssertEqual(list.map(\.copied), [base + 2 * day, base + day])
        XCTAssertEqual(try store.list(query: "", days: 12, now: base + 13 * day).map(\.id), [a])
        XCTAssertThrowsError(try store.load(id: b, days: 12, now: base + 13 * day))
        XCTAssertEqual(try store.clean(days: 12, now: base + 13 * day), 1)
        XCTAssertEqual(try store.clean(days: 12, now: base + 14 * day - 1), 0)
        XCTAssertEqual(try store.clean(days: 12, now: base + 14 * day), 1)
        XCTAssertTrue(try store.list(query: "", days: 200, now: base + 14 * day).isEmpty)
    }

    func testEncryptedReopenAndDifferentRepresentations() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("test.sqlite3").path
        let plain = "local-sample-" + UUID().uuidString
        let item = stringClip(plain)
        var parts = item.parts
        parts[0][NSPasteboard.PasteboardType.html.rawValue] = Data("<em>\(plain)</em>".utf8)
        let html = ClipboardItem(kind: .text, parts: parts)
        do {
            let store = try HistoryStore(path: path, key: key)
            let first = try store.record(item, at: base)
            XCTAssertNotEqual(try store.record(html, at: base + 1), first)
            for file in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                let bytes = try Data(contentsOf: file)
                XCTAssertNil(bytes.range(of: Data(plain.utf8)))
                XCTAssertNil(bytes.range(of: Data(plain.utf16.flatMap { [UInt8($0), 0] })))
            }
        }
        let wrongKeyStore = try HistoryStore(path: path, key: SymmetricKey(size: .bits256))
        XCTAssertThrowsError(try wrongKeyStore.list(query: "", days: 7, now: base + 2))
        let reopened = try HistoryStore(path: path, key: key)
        let list = try reopened.list(query: plain.uppercased(), days: 7, now: base + 2)
        XCTAssertEqual(list.count, 2)
        let first = try XCTUnwrap(list.first)
        XCTAssertEqual(try reopened.load(id: first.id, days: 7, now: base + 2).parts, parts)
        try reopened.remove(id: first.id)
        XCTAssertEqual(try reopened.list(query: "", days: 7, now: base + 2).count, 1)
        try reopened.clear()
        XCTAssertTrue(try reopened.list(query: "", days: 7, now: base + 2).isEmpty)
    }

    func testNoCountLimitAndSearchContinuation() throws {
        let store = try HistoryStore(path: ":memory:", key: key)
        for i in 1...250 {
            try store.record(stringClip(i.isMultiple(of: 2) ? "双数 \(i)" : "单数 \(i)"), at: base + Double(i))
        }
        let page = try store.list(query: "双数", limit: 70, offset: 70, days: 7, now: base + 250)
        XCTAssertEqual(page.count, 55)
        XCTAssertEqual(page.first?.title, "双数 110")
        XCTAssertEqual(page.last?.title, "双数 2")
        XCTAssertEqual(try store.list(query: "", limit: 500, days: 7, now: base + 250).count, 250)
        XCTAssertTrue(try store.list(query: "", days: 7, now: base + 250, cancelled: { true }).isEmpty)
        XCTAssertEqual(try store.clean(days: 1, now: base + day + 20), 20)
    }

    func testFailedInsertKeepsExistingHistory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("full.sqlite").path
        let store = try HistoryStore(path: path, key: key)
        let id = try store.record(stringClip("原有记录"), at: base)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        // 只阻止新写入，模拟底层返回磁盘写入失败，保留真实数据库读取路径。
        let sql = """
            CREATE TRIGGER failed_insert BEFORE INSERT ON history
            BEGIN SELECT RAISE(FAIL, 'database or disk is full'); END;
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        XCTAssertThrowsError(try store.record(stringClip("未写入"), at: base + 1))
        XCTAssertEqual(try store.list(query: "", days: 7, now: base + 3).map(\.id), [id])
        XCTAssertEqual(try store.load(id: id, days: 7, now: base + 3).text, "原有记录")
    }
}
