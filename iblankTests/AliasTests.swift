import AppKit
import XCTest
@testable import iblank

final class AliasTests: XCTestCase {
    private let first = ApplicationEntry(url: URL(fileURLWithPath: "/A.app"), id: "a", title: "编辑器")
    private let second = ApplicationEntry(url: URL(fileURLWithPath: "/B.app"), id: "b", title: "终端",
                                          otherNames: ["Terminal"])
    private let other = ApplicationEntry(url: URL(fileURLWithPath: "/C.app"), id: "c", title: "Clip")
    private let clipboard = Preferences.clipboardID

    func testSharedAliasesRemainSeparateAfterRestartEditAndRemoval() throws {
        let suite = "iblank.tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = Preferences(defaults: defaults)
        XCTAssertTrue(prefs.setAlias("clip", for: clipboard))
        XCTAssertTrue(prefs.setAlias("Clip", for: first.id))
        XCTAssertTrue(prefs.setAlias("C L I P", for: second.id))
        let restored = Preferences(defaults: defaults)
        XCTAssertEqual(restored.aliases.count, 3)
        let apps = [first, second, other]
        for q in ["cli", "clip", "CL IP"] {
            let results = LaunchResult.search(apps, query: q, aliases: restored.aliases)
            let ids = results.compactMap { result -> String? in
                switch result {
                case .clipboard: return clipboard
                case .app(let app): return app.id
                default: return nil
                }
            }
            XCTAssertEqual(ids.count, 4)
            XCTAssertEqual(Set(ids.prefix(3)), [clipboard, first.id, second.id])
            XCTAssertEqual(ids.last, other.id)
        }
        XCTAssertTrue(restored.setAlias("edit", for: first.id))
        XCTAssertTrue(restored.setAlias("", for: second.id))
        XCTAssertEqual(prefs.aliases, [clipboard: "clip", first.id: "edit"])
        XCTAssertTrue(restored.setAlias("edit", for: clipboard))
        XCTAssertTrue(restored.setAlias("", for: clipboard))
        XCTAssertEqual(prefs.aliases, [first.id: "edit"])
    }

    func testSavedListGroupsAliasesAndIncludesMissingApps() {
        let apps = [first, second, other]
        let aliases = [first.id: "Zone", second.id: "z O n e", clipboard: "clip", "removed": "left"]
        let items = AliasItem.items(entries: apps, aliases: aliases)
        XCTAssertEqual(items.count, aliases.count)
        XCTAssertEqual(items.map { ApplicationEntry.normalize($0.alias ?? "") }, ["clip", "left", "zone", "zone"])
        XCTAssertEqual(Set(items.map(\.id)), Set(aliases.keys))
        XCTAssertEqual(items.first?.title, "剪贴板")
        XCTAssertNil(items.first { $0.id == "removed" }?.app)
        for q in ["left", "removed"] {
            XCTAssertEqual(AliasItem.items(entries: apps, aliases: aliases, query: q).map(\.id), ["removed"])
        }
        XCTAssertTrue(AliasItem.items(entries: apps, aliases: [:]).isEmpty)
    }

    func testAddingAndSearchingUseTheCorrectTargets() {
        let apps = [first, second, other]
        let aliases = [first.id: "clip", clipboard: "clip"]
        func ids(_ q: String, adding: Bool = false) -> [String] {
            AliasItem.items(entries: apps, aliases: aliases, query: q, adding: adding).map(\.id)
        }
        XCTAssertEqual(ids("", adding: true), [second.id, other.id])
        XCTAssertEqual(ids("cli", adding: true), [other.id])
        XCTAssertEqual(Set(ids("clip").prefix(2)), [first.id, clipboard])
        XCTAssertEqual(ids("clip").count, 3)
        for q in ["zd", "终端", "zhongd", "trml"] {
            XCTAssertEqual(ids(q, adding: true), [second.id])
        }
        XCTAssertEqual(AliasItem.items(entries: apps, aliases: [:], query: "剪贴", adding: true).map(\.id), [clipboard])
        XCTAssertTrue(ids("不存在的搜索结果").isEmpty)
    }

    func testSelectionFollowsTargetWhenRowsReorderOrDisappear() {
        let list = AliasList(frame: NSRect(x: 0, y: 0, width: 484, height: 195))
        let items = AliasItem.items(entries: [first, second], aliases: [first.id: "clip", second.id: "clip"])
        list.show(items, selecting: second.id)
        XCTAssertEqual(list.selected?.id, second.id)
        list.show(items.reversed(), selecting: second.id)
        XCTAssertEqual(list.selected?.id, second.id)
        list.show([], selecting: second.id)
        XCTAssertNil(list.selected)
        list.show(items, selecting: nil)
        list.moveSelection(by: 1)
        XCTAssertEqual(list.selected?.id, items[1].id)
        list.moveSelection(by: 1)
        XCTAssertEqual(list.selected?.id, items[1].id)
    }
}
