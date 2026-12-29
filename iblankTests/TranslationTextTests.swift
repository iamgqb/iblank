import AppKit
import XCTest
@testable import iblank

@MainActor
final class TranslationTextTests: XCTestCase {
    func testDirectTranslationRetainsWhitespaceAndIgnoresDictionaryMarkers() throws {
        let source = "1. Hello 🧵\r\n\r\n[n.] 线\n  **\u{00E9}**\t${name}"
        let result = TranslationText.render(source, for: .direct(.toChinese))
        XCTAssertEqual(Array(result.string.utf8), Array(source.utf8))
        let body = try XCTUnwrap(result.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertGreaterThan(body.lineSpacing, 0)
        XCTAssertEqual(body.headIndent, 0)
        let tag = (source as NSString).range(of: "[n.]").location
        XCTAssertEqual(result.attribute(.foregroundColor, at: tag, effectiveRange: nil) as? NSColor, .labelColor)
    }

    func testDictionaryHeadwordAndHangingIndentsPreserveCharacterOffsets() throws {
        let source = "thread\n[英语] /θred/\n[n.] 线 🧵\n\n例句\n1. A thread.（一根线。）\n词源"
        let result = TranslationText.render(source, for: .dictionary(.toChinese))
        XCTAssertEqual(result.string, source)
        func attributes(_ part: String) -> [NSAttributedString.Key: Any] {
            result.attributes(at: (source as NSString).range(of: part).location, effectiveRange: nil)
        }
        let title = try XCTUnwrap(attributes("thread")[.font] as? NSFont)
        let reading = try XCTUnwrap(attributes("θred")[.font] as? NSFont)
        XCTAssertGreaterThan(title.pointSize, reading.pointSize)
        for prefix in ["[n.]", "1."] {
            let style = try XCTUnwrap(attributes(prefix)[.paragraphStyle] as? NSParagraphStyle)
            XCTAssertGreaterThan(style.headIndent, style.firstLineHeadIndent)
        }
        XCTAssertNotEqual(attributes("A thread")[.foregroundColor] as? NSColor,
                          attributes("一根线")[.foregroundColor] as? NSColor)
    }

    func testShortTranslationsAlignExamplesAndHandleMissingLabels() throws {
        let source = "Go! /ɡoʊ/\n\n1. 出发！ [动词] 催促对方\nGo!（走吧！）\n\n2. 开始！"
        let result = TranslationText.render(source, for: .alternatives)
        XCTAssertEqual(result.string, source)
        func style(_ part: String) throws -> NSParagraphStyle {
            let index = (source as NSString).range(of: part).location
            return try XCTUnwrap(result.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle)
        }
        XCTAssertEqual(try style("1.").headIndent, try style("走吧").firstLineHeadIndent)
        XCTAssertEqual(TranslationText.render("出发！", for: .alternatives).string, "出发！")
    }
}
