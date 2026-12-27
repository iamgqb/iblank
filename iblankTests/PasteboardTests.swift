import AppKit
import CryptoKit
import XCTest
@testable import iblank

final class PasteboardTests: XCTestCase {
    private var board: NSPasteboard!
    private var prefs: Preferences!
    private var defaults: UserDefaults!
    private let suite = "app.iblank.tests.\(UUID())"

    override func setUp() {
        board = .withUniqueName()
        defaults = UserDefaults(suiteName: suite)
        prefs = Preferences(defaults: defaults)
    }

    override func tearDown() {
        board.releaseGlobally()
        defaults.removePersistentDomain(forName: suite)
    }

    private func roundTrip(_ kind: ClipKind) throws -> ClipboardItem {
        let value = try XCTUnwrap(ClipboardItem.read(from: board))
        XCTAssertEqual(value.kind, kind)
        try value.write(to: board)
        let result = try XCTUnwrap(ClipboardItem.read(from: board))
        XCTAssertEqual(result.kind, kind)
        XCTAssertEqual(result.parts, value.parts)
        return result
    }

    func testTextEmailURLAndHex() throws {
        for (s, kind): (String, ClipKind) in [("一行\n第二行", .text), ("test@example.com", .email),
                                              ("https://example.com/", .link), ("#0aF", .color)] {
            board.clearContents()
            XCTAssertTrue(board.setString(s, forType: .string))
            let item = try roundTrip(kind)
            XCTAssertEqual(item.text, s)
            if kind == .color { XCTAssertEqual(item.colorName, "#00AAFF") }
        }
    }

    func testColorArchive() throws {
        board.declareTypes([.color], owner: nil)
        NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).write(to: board)
        let value = try roundTrip(.color)
        XCTAssertEqual(value.colorName, "#FF0000")
    }

    func testRichTextRoundTrip() throws {
        let item = NSPasteboardItem()
        item.setString("Example", forType: .string)
        item.setString("<b>Example</b>", forType: .html)
        item.setData(Data(#"{\rtf1\ansi\b Example}"#.utf8), forType: .rtf)
        board.clearContents()
        XCTAssertTrue(board.writeObjects([item]))
        let copy = try roundTrip(.text)
        XCTAssertEqual(copy.parts.first?.count, 3)
        XCTAssertEqual(copy.text, "Example")
    }

    func testImageThumbnailAndPreview() throws {
        let pixels = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1500, pixelsHigh: 900,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(pixels.representation(using: .png, properties: [:]))
        board.clearContents()
        XCTAssertTrue(board.setData(png, forType: .png))
        let value = try roundTrip(.image)
        XCTAssertEqual(value.imageData, png)
        XCTAssertEqual(value.label().title, "图片 · 1500 × 900")
        let thumbnail = try XCTUnwrap(value.label().thumbnail.flatMap { NSBitmapImageRep(data: $0) })
        XCTAssertEqual(thumbnail.pixelsWide, 60)
        XCTAssertEqual(thumbnail.pixelsHigh, 36)
        XCTAssertEqual(PreviewContent(item: value).image?.width, 1100)
        XCTAssertEqual(PreviewContent(item: value).image?.height, 660)

        let tiff = try XCTUnwrap(pixels.representation(using: .tiff, properties: [:]))
        board.clearContents()
        XCTAssertTrue(board.setData(tiff, forType: .tiff))
        let screenshot = try roundTrip(.image)
        XCTAssertEqual(screenshot.imageData, tiff)
        XCTAssertEqual(PreviewContent(item: screenshot).image?.width, 1100)
        XCTAssertNil(ClipboardItem.source(Data("invalid".utf8)).flatMap { ClipboardItem.scaled($0, maxPixels: 60) })
    }

    func testMultiFileReferencesAndMissingFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let urls = ["白色 键帽.txt", "Example.txt"].map { dir.appendingPathComponent($0) }
        for url in urls { try Data().write(to: url) }
        board.clearContents()
        XCTAssertTrue(board.writeObjects(urls as [NSURL]))
        let value = try roundTrip(.files)
        XCTAssertEqual(value.files.map(\.path), urls.map(\.path))
        try FileManager.default.removeItem(at: urls[0])
        XCTAssertTrue(PreviewContent(item: value).display.contains("已失效"))
        let previous = board.changeCount
        XCTAssertThrowsError(try value.write(to: board))
        XCTAssertEqual(board.changeCount, previous)
        XCTAssertTrue(FileManager.default.fileExists(atPath: urls[1].path))
    }

    func testStartSkipsOldCopyAndRestoreIsIgnored() throws {
        let service = HistoryService(prefs: prefs, board: board, openStore: {
            try HistoryStore(path: ":memory:", key: SymmetricKey(size: .bits256))
        })
        defer { service.stop() }
        try stringClip("此前").write(to: board)
        let started = expectation(description: "ready")
        service.onStatus = { started.fulfill() }
        service.start()
        wait(for: [started], timeout: 2)
        service.onStatus = nil
        XCTAssertTrue(service.recording)
        let arrived = expectation(description: "two external copies")
        arrived.expectedFulfillmentCount = 2
        service.onChange = { arrived.fulfill() }
        for s in ["first", "second"] {
            try stringClip(s).write(to: board)
            service.sample()
        }
        wait(for: [arrived], timeout: 2)
        let checked = expectation(description: "restore")
        service.perform({ try $0.list(query: "", days: 7) }) { before in
            do {
                let items = try before.get()
                XCTAssertEqual(items.map(\.title), ["second", "first"])
                try service.write(stringClip("first"))
                service.sample()
                XCTAssertEqual(self.board.string(forType: .string), "first")
                service.perform({ try $0.list(query: "", days: 7) }) { after in
                    XCTAssertEqual(try? after.get().map(\.id), items.map(\.id))
                    XCTAssertEqual(try? after.get().map(\.copied), items.map(\.copied))
                    checked.fulfill()
                }
            } catch { XCTFail("\(error)"); checked.fulfill() }
        }
        wait(for: [checked], timeout: 2)
    }

    func testCalculatorCopiesOnlyTheLatestNumberWithoutHistory() throws {
        let service = HistoryService(prefs: prefs, board: board, openStore: {
            XCTFail("未启用历史时无需打开历史库")
            throw ClipError.storage
        })
        for value in ["10.5", "11.25", "100", "-0.25"] {
            try service.copyResult(value)
            XCTAssertEqual(board.pasteboardItems?.count, 1)
            XCTAssertEqual(board.string(forType: .string), value)
            XCTAssertEqual(ClipboardItem.read(from: board)?.text, value)
        }
    }

    func testCopiedCalculationsEnterEnabledHistoryOnceAndDeduplicate() throws {
        let service = HistoryService(prefs: prefs, board: board, access: { _ in .alwaysAllow }) {
            try HistoryStore(path: ":memory:", key: SymmetricKey(size: .bits256))
        }
        defer { service.stop() }
        let started = expectation(description: "模拟剪贴板就绪")
        service.onStatus = { started.fulfill() }
        service.start()
        wait(for: [started], timeout: 2)
        service.onStatus = nil
        XCTAssertTrue(service.recording)
        let finished = expectation(description: "已保存复制的数字")
        var writes = 0
        service.onChange = { writes += 1 }
        for number in ["11.25", "100", "11.25"] {
            try service.copyResult(number)
            service.sample()
        }
        service.perform({ try $0.list(query: "", days: 7) }) { result in
            XCTAssertEqual(try? result.get().map(\.title), ["11.25", "100"])
            XCTAssertEqual(writes, 3)
            finished.fulfill()
        }
        wait(for: [finished], timeout: 2)
    }

    func testDenialStopsUntilExplicitRetry() throws {
        var state: NSPasteboard.AccessBehavior = .alwaysDeny
        let service = HistoryService(prefs: prefs, board: board, access: { _ in state }) {
            try HistoryStore(path: ":memory:", key: SymmetricKey(size: .bits256))
        }
        defer { service.stop() }
        let blocked = expectation(description: "access denied")
        service.onStatus = { blocked.fulfill() }
        service.start()
        wait(for: [blocked], timeout: 2)
        XCTAssertFalse(service.recording)
        XCTAssertEqual(service.problem, ClipError.accessDenied.localizedDescription)
        try stringClip("不可读").write(to: board)
        service.sample()
        state = .alwaysAllow
        let retried = expectation(description: "explicit retry")
        service.onStatus = { retried.fulfill() }
        service.start()
        wait(for: [retried], timeout: 2)
        XCTAssertTrue(service.recording)
        XCTAssertNil(service.problem)
        service.sample()
        let list = expectation(description: "denied content not imported on retry")
        service.perform({ try $0.list(query: "", days: 7) }) { result in
            XCTAssertEqual(try? result.get().count, 0)
            list.fulfill()
        }
        wait(for: [list], timeout: 2)
    }

    func testStorageAndKeychainFailuresStopMonitoring() {
        for reason in [ClipError.storage, ClipError.keychain] {
            let service = HistoryService(prefs: prefs, board: board, openStore: { throw reason })
            let failed = expectation(description: "stop")
            service.onStatus = { failed.fulfill() }
            service.start()
            wait(for: [failed], timeout: 2)
            XCTAssertFalse(service.recording)
            XCTAssertEqual(service.problem, reason.localizedDescription)
        }
    }
}
