// QueryParserTests.swift
// 测试查询语法解析器（多关键词 AND、app:/type:/pinned:、转义）与关键词命中高亮区间计算

import Foundation
import XCTest
@testable import HopClipCore

final class QueryParserTests: XCTestCase {
    func testEmptyAndWhitespaceOnlyQueries() {
        XCTAssertTrue(QueryParser.parse("").isEmpty)
        XCTAssertTrue(QueryParser.parse("   \t\u{3000}  ").isEmpty)
    }

    func testParsesCombinedFiltersAndPartitionsKeywords() {
        let query = QueryParser.parse("  app:Chrome  TYPE:rich  pinned:  剪贴板\u{3000}历史  Swift  swift ")

        XCTAssertFalse(query.isEmpty)
        XCTAssertEqual(query.appFilters, ["Chrome"])
        XCTAssertEqual(query.typeFilter, .rich)
        XCTAssertTrue(query.pinnedOnly)
        // 去重保序：swift 仅保留首次出现的 "Swift"
        XCTAssertEqual(query.keywords, ["剪贴板", "历史", "Swift"])
        XCTAssertEqual(query.ftsKeywords, ["剪贴板", "Swift"])
        XCTAssertEqual(query.shortKeywords, ["历史"])
    }

    func testPinnedSyntaxVariants() {
        XCTAssertTrue(QueryParser.parse("pinned:").pinnedOnly)
        XCTAssertTrue(QueryParser.parse("pinned:true").pinnedOnly)
        XCTAssertTrue(QueryParser.parse("PINNED:TRUE").pinnedOnly)
        XCTAssertFalse(QueryParser.parse("pinned:false").pinnedOnly)
        XCTAssertTrue(QueryParser.parse("pinned:false").keywords.isEmpty)
    }

    func testTypeFilterValuesAndUnknownCodeFallback() {
        XCTAssertEqual(QueryParser.parse("type:text").typeFilter, .text)
        XCTAssertEqual(QueryParser.parse("type:rich").typeFilter, .rich)
        XCTAssertEqual(QueryParser.parse("type:image").typeFilter, .image)
        XCTAssertEqual(QueryParser.parse("type:file").typeFilter, .file)

        // 输入中的半截前缀忽略，不当作正文词
        let incomplete = QueryParser.parse("app: type:")
        XCTAssertTrue(incomplete.isEmpty)

        // 未识别的 type:xxx（如代码中的 type:string）应回退为普通关键词
        let codeQuery = QueryParser.parse("type:string")
        XCTAssertNil(codeQuery.typeFilter)
        XCTAssertEqual(codeQuery.keywords, ["type:string"])
    }

    func testEscapesLikeWildcardsAndFTS5Terms() {
        XCTAssertEqual(QueryParser.makeEscapedLikePattern(for: "100%_a\\b"), "%100\\%\\_a\\\\b%")
        XCTAssertEqual(
            QueryParser.buildFTS5MatchExpression(for: ["foo\"bar", "剪贴板"]),
            "\"foo\"\"bar\" AND \"剪贴板\""
        )
    }

    func testHighlightRangeFinderMergesOverlapsAndIgnoresCase() {
        let text = "HopClip 无限剪贴板管理器 hopclip"
        // "剪贴" 与 "贴板" 在 "剪贴板" 上存在重叠，应合并为一个连续区间 "剪贴板"
        let ranges = HighlightRangeFinder.findRanges(in: text, keywords: ["hopclip", "剪贴", "贴板"])
        let slices = ranges.map { String(text[$0]) }
        XCTAssertEqual(slices, ["HopClip", "剪贴板", "hopclip"])
    }
}
