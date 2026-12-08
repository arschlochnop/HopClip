// SQLiteSearchServiceTests.swift
// 阶段 4 SearchService 单元测试：FTS5 trigram、1~2 字 LIKE 回退、多词 AND、app:/type:/pinned: 过滤、时间排序、高低频双路径一致性、分页与封顶计数

import Foundation
import XCTest
@testable import HopClipCore

final class SQLiteSearchServiceTests: XCTestCase {
    private var tempDir: URL!
    private var dbManager: DatabaseManager!
    private var blobStore: BlobStore!
    private var storage: SQLiteClipStorage!
    private var searchService: SQLiteSearchService!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HopClipSearchTests-\(UUID().uuidString)", isDirectory: true)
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
    }

    // MARK: - 1. FTS5 (>=3 字符)、1~2 字符 LIKE 回退与多关键词 AND

    func testFTSTrigramShortLikeFallbackAndMultiKeywordAND() async throws {
        let item1 = try await storage.save(
            ClipDraft(
                payload: .text("分布式系统架构设计：支持 100% 可用性与数据库分片"),
                sourceBundleID: "com.google.Chrome",
                sourceAppName: "Google Chrome",
                timestamp: 1_000
            )
        ).item

        let item2 = try await storage.save(
            ClipDraft(
                payload: .text("本地剪贴板历史管理器 HopClip 1000 万行压测"),
                sourceBundleID: "com.apple.dt.Xcode",
                sourceAppName: "Xcode",
                timestamp: 2_000
            )
        ).item

        let item3 = try await storage.save(
            ClipDraft(
                payload: .text("架构演进笔记：用户表 user_id 索引优化与 SQLite FTS5"),
                sourceBundleID: "com.apple.Notes",
                sourceAppName: "Notes",
                timestamp: 3_000
            )
        ).item

        // 1) >=3 字符走 FTS5 中文子串
        let ftsPage = try await searchService.search(rawText: "系统架构")
        XCTAssertEqual(ftsPage.items.map(\.id), [item1.id])

        // 2) 1~2 字符回退 LIKE（两字中文 "架构" 命中 item3、item1，按时间倒序）
        let twoCharPage = try await searchService.search(rawText: "架构")
        XCTAssertEqual(twoCharPage.items.map(\.id), [item3.id, item1.id])

        // 1 字中文 "压" 仅命中 item2
        let oneCharPage = try await searchService.search(rawText: "压")
        XCTAssertEqual(oneCharPage.items.map(\.id), [item2.id])

        // 3) LIKE 通配符转义安全："100%" 不得误匹配 "1000"；"user_id" 不得误匹配任意字符
        let percentPage = try await searchService.search(rawText: "100%")
        XCTAssertEqual(percentPage.items.map(\.id), [item1.id])
        let underscorePage = try await searchService.search(rawText: "user_id")
        XCTAssertEqual(underscorePage.items.map(\.id), [item3.id])

        // 4) 多关键词 AND：混合 >=3 字符（FTS5）+ 2 字符（LIKE）
        let mixedAND = try await searchService.search(rawText: "SQLite 架构")
        XCTAssertEqual(mixedAND.items.map(\.id), [item3.id])

        // 两个 2 字词 AND
        let shortAND = try await searchService.search(rawText: "架构 索引")
        XCTAssertEqual(shortAND.items.map(\.id), [item3.id])

        // 不全满足 AND 时返回空
        let missAND = try await searchService.search(rawText: "架构 HopClip")
        XCTAssertTrue(missAND.items.isEmpty)
    }

    // MARK: - 2. 过滤语法（app: / type: / pinned:）与组合查询

    func testFilterSyntaxAppTypePinnedAndCombinations() async throws {
        let png = try BlobStoreTests.makeSolidPNG(width: 300, height: 200)
        let rtf = Data("{\\rtf1\\ansi 富文本架构文档}".utf8)

        let plainText = try await storage.save(
            ClipDraft(
                payload: .text("纯文本架构文档"),
                sourceBundleID: "com.google.Chrome",
                sourceAppName: "Google Chrome",
                timestamp: 1_000
            )
        ).item

        let richText = try await storage.save(
            ClipDraft(
                payload: .richText(plainText: "富文本架构文档", rawData: rtf, format: .rtf),
                sourceBundleID: "com.google.Chrome",
                sourceAppName: "Google Chrome",
                timestamp: 2_000
            )
        ).item

        let image = try await storage.save(
            ClipDraft(
                payload: .image(pngData: png, width: 300, height: 200),
                sourceBundleID: "com.apple.Preview",
                sourceAppName: "Preview",
                timestamp: 3_000
            )
        ).item

        let file = try await storage.save(
            ClipDraft(
                payload: .files(["/Users/test/Desktop/architecture.pdf"]),
                sourceBundleID: "com.apple.finder",
                sourceAppName: "Finder",
                timestamp: 4_000
            )
        ).item

        // 置顶较旧的纯文本
        _ = try await storage.setPinned(id: plainText.id, isPinned: true)

        // type:text 同时命中纯文本与富文本，且置顶项在前
        let textType = try await searchService.search(rawText: "type:text")
        XCTAssertEqual(textType.items.map(\.id), [plainText.id, richText.id])

        // type:rich 仅命中富文本
        let richType = try await searchService.search(rawText: "type:rich")
        XCTAssertEqual(richType.items.map(\.id), [richText.id])

        // type:image 仅命中图片
        let imageType = try await searchService.search(rawText: "type:image")
        XCTAssertEqual(imageType.items.map(\.id), [image.id])

        // type:file 仅命中文件
        let fileType = try await searchService.search(rawText: "type:file")
        XCTAssertEqual(fileType.items.map(\.id), [file.id])

        // app: 按应用名与 bundle id 大小写不敏感子串匹配（走 apps 表 -> IN 索引）
        let chromeApp = try await searchService.search(rawText: "app:chrome")
        XCTAssertEqual(chromeApp.items.map(\.id), [plainText.id, richText.id])

        let bundleMatch = try await searchService.search(rawText: "app:com.apple.pre")
        XCTAssertEqual(bundleMatch.items.map(\.id), [image.id])

        // 不存在的 app 直接短路返回空
        let noApp = try await searchService.search(rawText: "app:nonexistent_xyz")
        XCTAssertTrue(noApp.items.isEmpty)
        let noAppCount = try await searchService.count(query: noApp.query)
        XCTAssertEqual(noAppCount, .exact(0))

        // pinned: 与 pinned:true
        let pinned1 = try await searchService.search(rawText: "pinned:")
        let pinned2 = try await searchService.search(rawText: "pinned:true")
        XCTAssertEqual(pinned1.items.map(\.id), [plainText.id])
        XCTAssertEqual(pinned2.items.map(\.id), [plainText.id])

        // 全组合：app:chrome + type:text + pinned: + 关键词 "架构文档"
        let combined = try await searchService.search(rawText: "app:chrome type:text pinned: 架构文档")
        XCTAssertEqual(combined.items.map(\.id), [plainText.id])
    }

    // MARK: - 3. 自适应 FTS5 双路径（低频 JOIN vs 高频索引倒序早停）结果与分页完全一致

    func testAdaptiveFTSSelectiveVsHighFrequencyPathsProduceIdenticalPages() async throws {
        var insertedIDs: [Int64] = []

        // 插入 35 条命中 "共通关键词" 的记录（含同时间戳并列）和 15 条干扰记录
        for i in 0..<50 {
            let text = i < 35
                ? "这是第 \(i) 条包含共通关键词的剪贴板测试记录"
                : "这是第 \(i) 条不包含目标词的普通记录"
            let saved = try await storage.save(
                ClipDraft(
                    payload: .text(text),
                    sourceBundleID: "com.apple.Safari",
                    sourceAppName: "Safari",
                    timestamp: Double(10_000 + (i / 2) * 10)
                )
            )
            insertedIDs.append(saved.item.id)
        }

        // 置顶 2 条分散在早中期的命中项
        _ = try await storage.setPinned(id: insertedIDs[3], isPinned: true)
        _ = try await storage.setPinned(id: insertedIDs[20], isPinned: true)

        // 路径 A：阈值 5000 -> 走 FTS5 JOIN
        let selectiveService = SQLiteSearchService(databaseManager: dbManager, ftsSelectiveThreshold: 5_000)
        // 路径 B：阈值 2 -> 强制走高频词索引倒序扫描早停路径
        let highFreqService = SQLiteSearchService(databaseManager: dbManager, ftsSelectiveThreshold: 2)

        let query = selectiveService.parseQuery("共通关键词")

        func collectAllPages(using service: SQLiteSearchService) async throws -> [ClipListItem] {
            var all: [ClipListItem] = []
            var cursor: KeysetCursor? = nil
            repeat {
                let page = try await service.search(query: query, limit: 10, after: cursor)
                all.append(contentsOf: page.items)
                cursor = page.nextCursor
                if !page.hasMore { break }
            } while true
            return all
        }

        let selectiveItems = try await collectAllPages(using: selectiveService)
        let highFreqItems = try await collectAllPages(using: highFreqService)

        XCTAssertEqual(selectiveItems.count, 35)
        XCTAssertEqual(selectiveItems, highFreqItems)
        // 验证前 2 条为置顶项
        XCTAssertEqual(selectiveItems.prefix(2).map(\.id), [insertedIDs[20], insertedIDs[3]])
    }

    // MARK: - 4. 封顶异步计数（exact vs capped "10,000+"）

    func testCappedAsyncCountBehavior() async throws {
        for i in 0..<25 {
            _ = try await storage.save(
                ClipDraft(
                    payload: .text("封顶计数验证样本 #\(i)"),
                    sourceBundleID: "com.apple.Terminal",
                    sourceAppName: "Terminal",
                    timestamp: Double(1_000 + i)
                )
            )
        }

        let query = searchService.parseQuery("封顶计数")

        let exactCount = try await searchService.count(query: query, cap: 50)
        XCTAssertEqual(exactCount, .exact(25))
        XCTAssertEqual(exactCount.displayText, "25 条")

        let cappedCount = try await searchService.count(query: query, cap: 10)
        XCTAssertEqual(cappedCount, .capped(10))
        XCTAssertEqual(cappedCount.displayText, "10+")

        // 空查询计数同样受 cap 保护
        let emptyCapped = try await searchService.count(query: SearchQuery(rawText: ""), cap: 20)
        XCTAssertEqual(emptyCapped, .capped(20))
    }

    // MARK: - 5. v2 CJK 二元切分索引（2 字中文词查询与删除同步）

    func testCJKBigramIndexSyncsOnInsertAndDelete() async throws {
        XCTAssertTrue(CJKTokenizer.isTwoCharCJK("貔貅"))
        XCTAssertFalse(CJKTokenizer.isTwoCharCJK("貔"))
        XCTAssertFalse(CJKTokenizer.isTwoCharCJK("貔貅雕"))
        XCTAssertFalse(CJKTokenizer.isTwoCharCJK("ab"))
        XCTAssertEqual(CJKTokenizer.bigramDocument(from: "分布式系统"), "分布 布式 式系 系统")

        let item = try await storage.save(
            ClipDraft(
                payload: .text("罕见二字词貔貅测试内容"),
                sourceBundleID: "com.google.Chrome",
                sourceAppName: "Google Chrome",
                timestamp: 5_000
            )
        ).item

        let hitsBeforeDelete = try await searchService.search(rawText: "貔貅")
        XCTAssertEqual(hitsBeforeDelete.items.map(\.id), [item.id])
        let countBeforeDelete = try await searchService.count(query: hitsBeforeDelete.query)
        XCTAssertEqual(countBeforeDelete, .exact(1))

        // 删除后 clips_cjk_ad 触发器必须自动清理 clips_cjk_fts
        let deleted = try await storage.delete(id: item.id)
        XCTAssertTrue(deleted)

        let hitsAfterDelete = try await searchService.search(rawText: "貔貅")
        XCTAssertTrue(hitsAfterDelete.items.isEmpty)
        let countAfterDelete = try await searchService.count(query: hitsAfterDelete.query)
        XCTAssertEqual(countAfterDelete, .exact(0))
    }
}
