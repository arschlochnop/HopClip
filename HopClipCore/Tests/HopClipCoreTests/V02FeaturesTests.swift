// V02FeaturesTests.swift
// 验证 v0.2.0 核心能力：DB v3 迁移、时间范围解析与检索、图片离线 OCR 入库与多路全文检索

import Foundation
import GRDB
import XCTest
@testable import HopClipCore

private struct StubOCRService: ImageOCRServiceProtocol {
    let resultByByteCount: [Int: String?]

    func recognizeText(fromImageData data: Data) async throws -> String? {
        resultByByteCount[data.count] ?? nil
    }
}

final class V02FeaturesTests: XCTestCase {
    private var tempDir: URL!
    private var dbManager: DatabaseManager!
    private var blobStore: BlobStore!
    private var storage: SQLiteClipStorage!
    private var searchService: SQLiteSearchService!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HopClipV02Tests-\(UUID().uuidString)", isDirectory: true)
        let paths = StoragePaths(rootDirectoryURL: tempDir)
        try paths.ensureDirectoriesExist()
        dbManager = try DatabaseManager(databaseURL: paths.databaseURL)
        blobStore = try BlobStore(
            blobsDirectoryURL: paths.blobsDirectoryURL,
            thumbnailsDirectoryURL: paths.thumbnailsDirectoryURL
        )
        storage = SQLiteClipStorage(databaseManager: dbManager, blobStore: blobStore)
        searchService = SQLiteSearchService(databaseManager: dbManager)
    }

    override func tearDownWithError() throws {
        searchService = nil
        storage = nil
        blobStore = nil
        dbManager = nil
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testV3MigrationCreatesTablesColumnsAndValidThreeColumnFTS() async throws {
        let tables = try await dbManager.dbPool.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        XCTAssertTrue(tables.contains("tags"))
        XCTAssertTrue(tables.contains("clip_tags"))
        XCTAssertTrue(tables.contains("snippets"))

        let clipColumns = try await dbManager.dbPool.read { db in
            try Row.fetchAll(db, sql: "PRAGMA table_info(clips)").compactMap { $0["name"] as String? }
        }
        XCTAssertTrue(clipColumns.contains("title"))
        XCTAssertTrue(clipColumns.contains("ocr_text"))
        XCTAssertTrue(clipColumns.contains("ocr_status"))
        XCTAssertTrue(clipColumns.contains("pin_shortcut"))

        _ = try await storage.save(ClipDraft(payload: .text("Hello HopClip v3")))
        try await dbManager.verifyFTSIntegrity()
    }

    func testQueryParserParsesTimeRangeSyntaxes() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 15, minute: 30))!

        let todayQuery = QueryParser.parse("time:today 发票", now: now, calendar: calendar)
        XCTAssertEqual(todayQuery.keywords, ["发票"])
        let startOfToday = calendar.startOfDay(for: now).timeIntervalSince1970
        XCTAssertEqual(todayQuery.timeRange?.startTimestamp, startOfToday)
        XCTAssertNil(todayQuery.timeRange?.endTimestamp)

        let yesterdayQuery = QueryParser.parse("time:yesterday", now: now, calendar: calendar)
        let startOfYesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now))!.timeIntervalSince1970
        XCTAssertEqual(yesterdayQuery.timeRange?.startTimestamp, startOfYesterday)
        XCTAssertEqual(yesterdayQuery.timeRange?.endTimestamp, startOfToday)

        let rangeQuery = QueryParser.parse("after:2026-12-01 before:2026-12-05 sql", now: now, calendar: calendar)
        XCTAssertEqual(rangeQuery.keywords, ["sql"])
        let expectedStart = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1))!.timeIntervalSince1970
        let expectedEnd = calendar.date(from: DateComponents(year: 2026, month: 12, day: 6))!.timeIntervalSince1970
        XCTAssertEqual(rangeQuery.timeRange?.startTimestamp, expectedStart)
        XCTAssertEqual(rangeQuery.timeRange?.endTimestamp, expectedEnd)

        // 半截输入忽略不当正文关键词
        let partialQuery = QueryParser.parse("time: after: before:", now: now, calendar: calendar)
        XCTAssertTrue(partialQuery.isEmpty)
    }

    func testSearchFiltersByTimeRange() async throws {
        let now: TimeInterval = 1_796_700_000
        _ = try await storage.save(ClipDraft(payload: .text("recent deploy log"), timestamp: now - 600))
        _ = try await storage.save(ClipDraft(payload: .text("last week deploy log"), timestamp: now - 5 * 86_400))
        _ = try await storage.save(ClipDraft(payload: .text("ancient deploy log"), timestamp: now - 40 * 86_400))

        let last7Days = TimeRangeFilter(startTimestamp: now - 7 * 86_400, endTimestamp: nil)
        let query = SearchQuery(rawText: "deploy", keywords: ["deploy"], timeRange: last7Days)
        let page = try await searchService.search(query: query, limit: 50, after: nil)
        let count = try await searchService.count(query: query, cap: 100)

        XCTAssertEqual(page.items.count, 2)
        XCTAssertEqual(count, .exact(2))
        XCTAssertFalse(page.items.contains { $0.previewText.contains("ancient") })
    }

    func testOCRWorkerIndexesImageTextAcrossTrigramCJKBigramAndShortLike() async throws {
        // 生成两张最小合法 PNG 图片（区分字节长度以便 Stub 返回不同 OCR 文本）
        let img1Data = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
            0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
            0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
            0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
            0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
            0x42, 0x60, 0x82
        ])
        var img2Data = img1Data
        img2Data.append(contentsOf: [0x00, 0x00]) // 改变字节大小与哈希，模拟无文字图片

        let saved1 = try await storage.save(ClipDraft(
            payload: .image(pngData: img1Data, width: 1200, height: 800),
            sourceBundleID: "com.tencent.xinWeChat",
            sourceAppName: "微信"
        ))
        let saved2 = try await storage.save(ClipDraft(
            payload: .image(pngData: img2Data, width: 640, height: 480),
            sourceBundleID: "com.apple.Preview",
            sourceAppName: "预览"
        ))

        let pendingBefore = try await storage.fetchPendingOCRImages(limit: 10)
        XCTAssertEqual(pendingBefore.count, 2)

        let stub = StubOCRService(resultByByteCount: [
            img1Data.count: "发票号码 88219402\nSQLITE_BUSY 数据库锁",
            img2Data.count: nil
        ])
        let defaultsSuite = UserDefaults(suiteName: "HopClipOCRTest-\(UUID().uuidString)")!
        let worker = OCRWorker(
            storage: storage,
            ocrService: stub,
            settingsStore: OCRSettingsStore(userDefaults: defaultsSuite),
            interItemDelayNanoseconds: 0
        )

        let updated1 = await worker.processImmediately(clipID: saved1.item.id)
        let updated2 = await worker.processImmediately(clipID: saved2.item.id)

        XCTAssertEqual(updated1?.ocrStatus, .completed)
        XCTAssertEqual(updated1?.ocrText, "发票号码 88219402\nSQLITE_BUSY 数据库锁")
        XCTAssertNil(updated1?.textContent, "OCR 文本不得污染原图 textContent")
        XCTAssertEqual(updated2?.ocrStatus, .emptyOrFailed)
        XCTAssertNil(updated2?.ocrText)

        let pendingAfter = try await storage.fetchPendingOCRImages(limit: 10)
        XCTAssertTrue(pendingAfter.isEmpty)

        // 1. >=3 字符 trigram FTS5 检索截图 OCR 文本
        let trigramPage = try await searchService.search(query: QueryParser.parse("SQLITE_BUSY"), limit: 20, after: nil)
        XCTAssertEqual(trigramPage.items.map(\.id), [saved1.item.id])
        XCTAssertTrue(trigramPage.items[0].hasOCRText)

        // 2. 2 字中文 CJK bigram 倒排索引检索截图 OCR 文本
        let cjkPage = try await searchService.search(query: QueryParser.parse("发票"), limit: 20, after: nil)
        XCTAssertEqual(cjkPage.items.map(\.id), [saved1.item.id])

        // 3. 1 字 LIKE 回退检索截图 OCR 文本
        let shortPage = try await searchService.search(query: QueryParser.parse("锁"), limit: 20, after: nil)
        XCTAssertEqual(shortPage.items.map(\.id), [saved1.item.id])

        // 4. 组合 type:image 过滤
        let combinedPage = try await searchService.search(query: QueryParser.parse("type:image 88219402"), limit: 20, after: nil)
        XCTAssertEqual(combinedPage.items.map(\.id), [saved1.item.id])

        try await dbManager.verifyFTSIntegrity()
    }

    func testFetchPreviewItemTruncatesLargeTextAtSQLiteLayerWithoutAffectingFullFetch() async throws {
        let largeText = String(repeating: "LogEntry-中文日志-", count: 8_000) // ~112,000 chars
        let saved = try await storage.save(ClipDraft(payload: .text(largeText)))

        let preview = try await storage.fetchPreviewItem(id: saved.item.id, maxTextChars: 20_000)
        XCTAssertNotNil(preview)
        // SUBSTR(text_content, 1, 20001) 只取 20,001 字符，避免整块大文本读入内存
        XCTAssertEqual(preview?.textContent?.count, 20_001)
        XCTAssertEqual(preview?.charCount, largeText.count)

        let full = try await storage.fetchItem(id: saved.item.id)
        XCTAssertEqual(full?.textContent?.count, largeText.count)
    }
}
