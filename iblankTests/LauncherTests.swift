import XCTest
import AppKit
import Carbon.HIToolbox
@testable import iblank

final class LauncherTests: XCTestCase {
    func testPanelMaterialKeepsTransparentCornersWhenResized() throws {
        let panel = FloatingPanel()
        let surface = PanelSurface(frame: .zero)
        panel.contentView = surface
        let radius = try XCTUnwrap(surface.layer?.cornerRadius)
        XCTAssertGreaterThan(radius, 0)
        XCTAssertFalse(panel.isOpaque)
        XCTAssertEqual(panel.backgroundColor.alphaComponent, 0)
        for size in [NSSize(width: 600, height: 62), NSSize(width: 600, height: 430),
                     NSSize(width: 780, height: 511), NSSize(width: 600, height: 62)] {
            panel.setContentSize(size)
            let mask = try XCTUnwrap(surface.maskImage)
            XCTAssertEqual(mask.capInsets.left, radius)
            for scale in [1, 2] {
                let width = Int(size.width) * scale, height = Int(size.height) * scale
                let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil,
                    pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                mask.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
                NSGraphicsContext.restoreGraphicsState()
                let edge = 2 * scale
                for x in [edge, width - 1 - edge] {
                    for y in [edge, height - 1 - edge] {
                        XCTAssertEqual(bitmap.colorAt(x: x, y: y)?.alphaComponent, 0)
                    }
                    XCTAssertEqual(bitmap.colorAt(x: x, y: height / 2)?.alphaComponent, 1)
                }
                XCTAssertEqual(bitmap.colorAt(x: Int(radius) * scale, y: edge)?.alphaComponent, 1)
                XCTAssertEqual(bitmap.colorAt(x: width / 2, y: height / 2)?.alphaComponent, 1)
            }
        }
    }

    func testLocalizedSystemTerminal() throws {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        let terminal = try XCTUnwrap(ApplicationEntry.read(url))
        for word in ["终端", "zd", "zhongd", "zhongduan", "terminal", "TER MINAL"] {
            let results = ApplicationEntry.search([terminal], query: word, aliases: [:])
            XCTAssertEqual(results, [terminal], word)
        }
    }

    func testSearchRankingAndOnlyOneClipboardEntry() throws {
        let a = ApplicationEntry(url: URL(fileURLWithPath: "/a"), id: "a", title: "微信", otherNames: ["WeChat"])
        let b = ApplicationEntry(url: URL(fileURLWithPath: "/b"), id: "b", title: "WX")
        XCTAssertEqual(ApplicationEntry.search([a, b], query: "wx", aliases: [:]), [b, a])
        XCTAssertEqual(ApplicationEntry.search([a, b], query: "wx", aliases: ["a": "wX"]), [a, b])
        XCTAssertTrue(LaunchResult.search([a, b], query: " ", aliases: [:]).isEmpty)
        let custom = LaunchResult.search([a, b], query: "jtb", aliases: [a.id: "jtb"])
        guard case .app(let first) = custom.first else { return XCTFail("精确应用别名应置顶") }
        XCTAssertEqual(first.id, a.id)
        for name in ["剪贴板", "CB", "jiantieban", "jtb"] {
            let results = LaunchResult.search([a, b], query: name, aliases: [Preferences.clipboardID: "cb"])
            XCTAssertEqual(results.count, 1)
            guard case .clipboard = results.first else { return XCTFail(name) }
        }
    }

    func testClipboardAliasPrefixBeatsAppNamesAndAppearsOnce() {
        let apps = ["CLI", "Click", "Client", "ColorSync Utility"].map {
            ApplicationEntry(url: URL(fileURLWithPath: "/\($0).app"), id: $0, title: $0)
        }
        let aliases = [Preferences.clipboardID: "Clip"]
        for term in ["c", "cl", "cli", "C L I", "clip"] {
            let results = LaunchResult.search(apps, query: term, aliases: aliases)
            let positions = results.indices.filter { if case .clipboard = results[$0] { return true }; return false }
            XCTAssertEqual(positions, [0], term)
        }
        // 改掉别名后，英文命令自身的前缀不再享有别名优先级。
        let renamed = LaunchResult.search(apps, query: "cli", aliases: [Preferences.clipboardID: "pb"])
        guard case .app(let first) = renamed.first, case .clipboard = renamed.last else {
            return XCTFail("旧别名不应继续置顶")
        }
        XCTAssertEqual(first.title, "CLI")
    }

    func testExactAndShorterAliasesWinAcrossAppsAndClipboard() {
        let named = ApplicationEntry(url: URL(fileURLWithPath: "/Cli"), id: "named", title: "CLI")
        let custom = ApplicationEntry(url: URL(fileURLWithPath: "/Editor"), id: "editor", title: "Editor")
        let apps = [named, custom]
        func results(_ alias: String, _ clipboard: String) -> [String] {
            LaunchResult.search(apps, query: "cli", aliases: [custom.id: alias, Preferences.clipboardID: clipboard])
                .map { result in
                    switch result {
                    case .app(let item): return item.id
                    case .clipboard: return "clipboard"
                    default: return "unexpected"
                    }
                }
        }
        XCTAssertEqual(results("cli", "clip"), ["editor", "clipboard", "named"])
        XCTAssertEqual(results("client", "cli"), ["clipboard", "editor", "named"])
        XCTAssertEqual(results("client", "clip"), ["clipboard", "editor", "named"])
        XCTAssertEqual(results("clip", "client"), ["editor", "clipboard", "named"])
    }

    func testSkippedLettersRespectOrderAndKeepExactMatchesFirst() {
        func app(_ name: String) -> ApplicationEntry {
            ApplicationEntry(url: URL(fileURLWithPath: "/\(name).app"), id: name, title: name)
        }
        let shottr = app("Shottr")
        let loose = app("ScreenOutputTool")
        let exact = app("SOT")
        let prefix = app("Sotter")
        let substring = app("MySot")
        let custom = app("Custom")
        let apps = [loose, substring, shottr, exact, prefix, custom]
        for term in ["sot", "S O T", "sottr", "str", "sttr", "sho", "Shottr"] {
            XCTAssertEqual(ApplicationEntry.search([shottr], query: term, aliases: [:]), [shottr], term)
        }
        for term in ["tos", "soot", "stttr", "sotx"] {
            XCTAssertTrue(ApplicationEntry.search([shottr], query: term, aliases: [:]).isEmpty, term)
        }
        XCTAssertEqual(ApplicationEntry.search(apps, query: "sot", aliases: [custom.id: "sot"]),
                       [custom, exact, prefix, substring, shottr, loose])
        let results = LaunchResult.search([loose, shottr], query: "sot", aliases: [:])
        guard case .app(let first) = results.first else { return XCTFail("没有应用结果") }
        XCTAssertEqual(first, shottr)
    }

    func testFuzzyNamesPinyinAndAliasesStayIndependent() {
        let entry = ApplicationEntry(url: URL(fileURLWithPath: "/a"), id: "test",
                                     title: "终端工具", otherNames: ["Terminal", "工具箱"])
        let aliases = [entry.id: "console"]
        for query in ["终工", "trml", "zhgd", "zdj", "csl"] {
            XCTAssertEqual(ApplicationEntry.search([entry], query: query, aliases: aliases), [entry], query)
        }
        for query in ["term工", "zhojd"] {
            XCTAssertTrue(ApplicationEntry.search([entry], query: query, aliases: aliases).isEmpty)
        }
    }

    func testIconsAreCoalescedAndLateResultsCannotOverwriteReusedCells() throws {
        let app = ApplicationEntry(url: URL(fileURLWithPath: "/Example.app"), id: "test", title: "Example")
        let pixels = try XCTUnwrap(CGContext(data: nil, width: 52, height: 52, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let rendered = expectation(description: "同一个图标只在后台生成一次")
        rendered.assertForOverFulfill = true
        let cache = NSCache<NSURL, NSImage>()
        let icons = ApplicationIconCache(cache: cache) { _ in
            XCTAssertFalse(Thread.isMainThread)
            rendered.fulfill()
            return pixels
        }
        let cell = ResultCell(frame: .zero)
        cell.setApplication(app, detail: "", icons: icons)
        let replacement = NSImage(size: NSSize(width: 16, height: 16))
        cell.set("剪贴板", detail: "cb", icon: replacement)
        let ready = expectation(description: "首次回调到达")
        icons.load(app.url) { icon in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertTrue(cell.glyph.image === replacement)
            // 模拟内存紧张时缓存刚写入就被回收。
            cache.removeAllObjects()
            cell.setApplication(app, detail: "", icons: icons)
            XCTAssertTrue(cell.glyph.image === icon)
            ready.fulfill()
        }
        wait(for: [rendered, ready], timeout: 3)
    }

    func testRegistrationFailureDoesNotDropCurrentKey() throws {
        let owner = GlobalShortcut()
        let other = GlobalShortcut()
        let mask = UInt32(cmdKey | optionKey | shiftKey | controlKey)
        let first = Shortcut(key: UInt32(kVK_ANSI_I), modifiers: mask, label: "I")
        let second = Shortcut(key: UInt32(kVK_ANSI_U), modifiers: mask, label: "U")
        try XCTSkipUnless(owner.bind(first) && other.bind(second), "两个临时测试组合键需可用")
        XCTAssertFalse(owner.bind(second))
        XCTAssertEqual(owner.current, first)
        XCTAssertTrue(owner.bind(first))
    }

    func testPreferencesSurviveRestartAndKeepReservedCommands() throws {
        let suite = "iblank.tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = Preferences(defaults: defaults)
        XCTAssertFalse(prefs.historyEnabled)
        XCTAssertEqual(prefs.shortcut, .standard)
        XCTAssertEqual(prefs.days, 7)
        prefs.days = 12
        prefs.days = -2
        prefs.days = 0
        XCTAssertTrue(prefs.setAlias("  W X  ", for: "wechat"))
        XCTAssertTrue(prefs.setAlias("wx", for: "other"))
        XCTAssertTrue(prefs.setAlias("cb", for: "another"))
        XCTAssertFalse(prefs.setAlias("退出 iblank", for: "other"))
        XCTAssertTrue(prefs.setAlias("pb", for: Preferences.clipboardID))
        let restored = Preferences(defaults: defaults)
        XCTAssertEqual(restored.days, 12)
        XCTAssertEqual(restored.clipboardAlias, "pb")
        XCTAssertEqual(restored.aliases["wechat"], "W X")
        XCTAssertEqual(restored.aliases["other"], "wx")
        XCTAssertEqual(restored.aliases["another"], "cb")
        XCTAssertTrue(restored.setAlias("", for: "wechat"))
        XCTAssertNil(restored.aliases["wechat"])
        XCTAssertEqual(restored.aliases["other"], "wx")
    }

    func testNewRemovedAndDuplicateApplication() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let path = dir.appendingPathComponent("Example.app")
        let contents = path.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = "app.iblank.test.\(UUID())"
        let info = ["CFBundleIdentifier": id, "CFBundleDisplayName": "测试工具"]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        let apps = ApplicationIndex.scan(spotlight: [path.path, path.path])
        XCTAssertEqual(apps.filter { $0.id == id }.count, 1)
        XCTAssertTrue(apps.contains { $0.id == id && $0.initials.contains("csgj") })
        try FileManager.default.removeItem(at: path)
        XCTAssertFalse(ApplicationIndex.scan(spotlight: [path.path]).contains { $0.id == id })
    }
}
