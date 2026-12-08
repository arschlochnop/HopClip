// SQLiteClipStorageTests.swift
// 阶段 1 Storage 层核心单元测试：WAL/Schema、去重与富文本升级、FTS5 同步、中文子串搜索、Keyset 分页、超 1MB 文本截断入库

import Foundation
import GRDB
import XCTest
@testable import HopClipCore

final class SQLiteClipStorageTests: XCTestCase {
    private var tempDir: URL!
    private var paths: StoragePaths!
    private var dbManager: DatabaseManager!
    private var blobStore: BlobStore!
    private var storage: SQLiteClipStorage!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HopClipStorageTests-\(UUID().uuidString)", isDirectory: true)
        paths = StoragePaths(rootDirectoryURL: tempDir)
        try paths.ensureDirectoriesExist()
        dbManager = try DatabaseManager(databaseURL: paths.databaseURL)
        blobStore = try BlobStore(
            blobsDirectoryURL: paths.blobsDirectoryURL,
            thumbnailsDirectoryURL: paths.thumbnailsDirectoryURL
        )
        storage = SQLiteClipStorage(databaseManager: dbManager, blobStore: blobStore)
    }

    override func tearDownWithError() throws {
        storage = nil
        blobStore = nil
        dbManager = nil
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - 1. 数据库初始化、WAL 模式与索引计划验证

    func testWALModeAndSchemaIndexes() async throws {
        let mode = try await dbManager.journalMode()
        XCTAssertEqual(mode.lowercased(), "wal")

        let indexNames: [String] = try await dbManager.dbPool.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'clips'"
            )
        }
        XCTAssertTrue(indexNames.contains("idx_clips_list_order"))
        XCTAssertTrue(indexNames.contains("idx_clips_last_used_at"))
        XCTAssertTrue(indexNames.contains("idx_clips_type_order"))
        XCTAssertTrue(indexNames.contains("idx_clips_source_bundle_order"))

        // 验证 Keyset 分页查询走 idx_clips_list_order，不产生临时排序 B-Tree
        let queryPlanDetails: [String] = try await dbManager.dbPool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    EXPLAIN QUERY PLAN
                    SELECT \(ClipListItem.selectColumnSQL)
                    FROM clips
                    WHERE (is_pinned, last_used_at, id) < (0, 1000.0, 50)
                    ORDER BY is_pinned DESC, last_used_at DESC, id DESC
                    LIMIT 51
                    """
            )
            return rows.compactMap { $0["detail"] as? String }
        }
        let joinedPlan = queryPlanDetails.joined(separator: " | ")
        XCTAssertTrue(joinedPlan.contains("idx_clips_list_order"), "查询计划应命中 idx_clips_list_order，实际：\(joinedPlan)")
        XCTAssertFalse(joinedPlan.contains("USE TEMP B-TREE"), "Keyset 分页不应触发临时排序，实际：\(joinedPlan)")
    }

    // MARK: - 2. 去重与纯文本升级为富文本

    func testDeduplicationPreservesCreatedAtSourceAppAndPinState() async throws {
        let first = try await storage.save(
            ClipDraft(
                payload: .text("Hello HopClip"),
                sourceBundleID: "com.apple.Safari",
                sourceAppName: "Safari",
                timestamp: 1_000
            )
        )
        XCTAssertEqual(first.action, .inserted)
        XCTAssertEqual(first.item.useCount, 1)
        XCTAssertFalse(first.item.isPinned)

        // 插入另一条较新的记录
        let middle = try await storage.save(
            ClipDraft(
                payload: .text("Second item"),
                sourceBundleID: "com.apple.Notes",
                sourceAppName: "Notes",
                timestamp: 2_000
            )
        )
        XCTAssertEqual(middle.action, .inserted)

        // 从不同应用再次复制第一条相同内容
        let duplicate = try await storage.save(
            ClipDraft(
                payload: .text("Hello HopClip"),
                sourceBundleID: "com.google.Chrome",
                sourceAppName: "Google Chrome",
                timestamp: 3_000
            )
        )
        XCTAssertEqual(duplicate.action, .deduplicated)
        XCTAssertEqual(duplicate.item.id, first.item.id)
        // 总数不变
        let count = try await storage.totalCount()
        XCTAssertEqual(count, 2)
        // 更新 last_used_at 且 use_count + 1
        XCTAssertEqual(duplicate.item.lastUsedAt, 3_000)
        XCTAssertEqual(duplicate.item.useCount, 2)
        // 不改变 is_pinned、created_at 与首次来源应用
        XCTAssertFalse(duplicate.item.isPinned)
        XCTAssertEqual(duplicate.item.createdAt, 1_000)
        XCTAssertEqual(duplicate.item.sourceBundleID, "com.apple.Safari")
        XCTAssertEqual(duplicate.item.sourceAppName, "Safari")

        // 排到普通列表最前
        let page = try await storage.fetchPage(limit: 10, after: nil)
        XCTAssertEqual(page.items.map(\.id), [first.item.id, middle.item.id])

        // 粘贴历史条目时，use_count 同样 +1 并更新 last_used_at
        let pasted = try await storage.markUsed(id: middle.item.id, at: 4_000)
        XCTAssertEqual(pasted?.useCount, 2)
        XCTAssertEqual(pasted?.lastUsedAt, 4_000)

        let pageAfterPaste = try await storage.fetchPage(limit: 10, after: nil)
        XCTAssertEqual(pageAfterPaste.items.map(\.id), [middle.item.id, first.item.id])
    }

    func testPlainTextUpgradesToRichTextOnDuplicate() async throws {
        let plain = "这是一段既可能纯文本也可能富文本复制的文字"
        let rtfData = Data("{\\rtf1\\ansi \(plain)}".utf8)

        let inserted = try await storage.save(
            ClipDraft(
                payload: .text(plain),
                sourceBundleID: "com.apple.TextEdit",
                sourceAppName: "TextEdit",
                timestamp: 1_000
            )
        )
        XCTAssertEqual(inserted.action, .inserted)
        XCTAssertEqual(inserted.item.type, .text)
        XCTAssertNil(inserted.item.blobPath)
        XCTAssertNil(inserted.item.richFormat)

        // 再次复制相同纯文本，但携带 RTF 富文本数据 -> 应合并为同一条并升级为 rich_text
        let upgraded = try await storage.save(
            ClipDraft(
                payload: .richText(plainText: plain, rawData: rtfData, format: .rtf),
                sourceBundleID: "com.microsoft.Word",
                sourceAppName: "Word",
                timestamp: 2_000
            )
        )
        XCTAssertEqual(upgraded.action, .upgradedToRichText)
        XCTAssertEqual(upgraded.item.id, inserted.item.id)
        XCTAssertEqual(upgraded.item.type, .richText)
        XCTAssertEqual(upgraded.item.richFormat, .rtf)
        XCTAssertEqual(upgraded.item.useCount, 2)
        XCTAssertEqual(upgraded.item.createdAt, 1_000)
        XCTAssertEqual(upgraded.item.lastUsedAt, 2_000)
        // 首次来源应用不更新
        XCTAssertEqual(upgraded.item.sourceBundleID, "com.apple.TextEdit")
        XCTAssertEqual(upgraded.item.sourceAppName, "TextEdit")

        let loadedRTF = try await storage.loadBlobData(for: upgraded.item)
        XCTAssertEqual(loadedRTF, rtfData)

        // 后续再次以纯文本复制，不得降级回 text，富文本数据保持完整
        let copyPlainAgain = try await storage.save(
            ClipDraft(
                payload: .text(plain),
                sourceBundleID: "com.apple.Terminal",
                sourceAppName: "Terminal",
                timestamp: 3_000
            )
        )
        XCTAssertEqual(copyPlainAgain.action, .deduplicated)
        XCTAssertEqual(copyPlainAgain.item.id, inserted.item.id)
        XCTAssertEqual(copyPlainAgain.item.type, .richText)
        XCTAssertEqual(copyPlainAgain.item.richFormat, .rtf)
        XCTAssertEqual(copyPlainAgain.item.useCount, 3)
        let persistedRTF = try await storage.loadBlobData(for: copyPlainAgain.item)
        XCTAssertEqual(persistedRTF, rtfData)

        let count = try await storage.totalCount()
        XCTAssertEqual(count, 1)
        try await dbManager.verifyFTSIntegrity()
    }

    func testImageAndFileDeduplicationAndCleanupOnDelete() async throws {
        let pngData = try BlobStoreTests.makeSolidPNG(width: 640, height: 320)

        let firstImg = try await storage.save(
            ClipDraft(
                payload: .image(pngData: pngData, width: 640, height: 320),
                sourceBundleID: "com.apple.Preview",
                sourceAppName: "Preview",
                timestamp: 100
            )
        )
        XCTAssertEqual(firstImg.action, .inserted)
        XCTAssertEqual(firstImg.item.previewText, "图片 640×320")
        let blobPath = try XCTUnwrap(firstImg.item.blobPath)
        let thumbPath = try XCTUnwrap(firstImg.item.thumbnailPath)
        let loadedImageData = try await storage.loadBlobData(for: firstImg.item)
        XCTAssertEqual(loadedImageData, pngData)

        // 重复保存相同 PNG -> 去重
        let dupImg = try await storage.save(
            ClipDraft(
                payload: .image(pngData: pngData, width: 640, height: 320),
                timestamp: 200
            )
        )
        XCTAssertEqual(dupImg.action, .deduplicated)
        XCTAssertEqual(dupImg.item.id, firstImg.item.id)
        XCTAssertEqual(dupImg.item.useCount, 2)

        // 删除后磁盘上的原图与缩略图均被清理
        let deleted = try await storage.delete(id: firstImg.item.id)
        XCTAssertTrue(deleted)
        XCTAssertFalse(FileManager.default.fileExists(atPath: blobStore.blobsDirectoryURL.appendingPathComponent(blobPath).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: blobStore.thumbnailsDirectoryURL.appendingPathComponent(thumbPath).path))

        // 文件引用保存与去重
        let files = ["/Users/test/Desktop/report.pdf", "/Users/test/Desktop/notes.md"]
        let file1 = try await storage.save(ClipDraft(payload: .files(files), timestamp: 300))
        let file2 = try await storage.save(ClipDraft(payload: .files(files), timestamp: 400))
        XCTAssertEqual(file1.action, .inserted)
        XCTAssertEqual(file2.action, .deduplicated)
        XCTAssertEqual(file1.item.previewText, "report.pdf 等 2 个文件")
        let loadedFileText = try await storage.loadFullText(for: file1.item)
        XCTAssertEqual(loadedFileText, files.joined(separator: "\n"))
    }

    // MARK: - 3. FTS5 同步触发器（增 / 改 / 删）与中文子串搜索

    func testFTSSyncTriggersAndChineseSubstringSearch() async throws {
        let item1 = try await storage.save(
            ClipDraft(
                payload: .text("macOS 无限历史剪贴板管理器 HopClip 支持毫秒级全量检索"),
                sourceBundleID: "com.apple.dt.Xcode",
                sourceAppName: "Xcode",
                timestamp: 100
            )
        ).item

        let item2 = try await storage.save(
            ClipDraft(
                payload: .text("分布式系统架构设计指南与数据库事务隔离级别详解"),
                sourceBundleID: "com.google.Chrome",
                sourceAppName: "Google Chrome",
                timestamp: 200
            )
        ).item

        let item3 = try await storage.save(
            ClipDraft(
                payload: .text("剪贴板同步协议与 \"C++\" 特殊符号测试: foo-bar"),
                sourceBundleID: "com.googlecode.iterm2",
                sourceAppName: "iTerm2",
                timestamp: 300
            )
        ).item

        // 1. 中文任意中间 3 字子串搜索
        let archHits = try await storage.searchFTSTrigram(term: "架构设", limit: 10)
        XCTAssertEqual(archHits.map(\.id), [item2.id])

        // 2. 跨多条命中时，验证排序为置顶优先 + last_used_at 倒序
        let clipHits = try await storage.searchFTSTrigram(term: "剪贴板", limit: 10)
        XCTAssertEqual(clipHits.map(\.id), [item3.id, item1.id])

        // 置顶较旧的 item1 后，item1 应排在 item3 前面
        _ = try await storage.setPinned(id: item1.id, isPinned: true)
        let clipHitsPinned = try await storage.searchFTSTrigram(term: "剪贴板", limit: 10)
        XCTAssertEqual(clipHitsPinned.map(\.id), [item1.id, item3.id])

        // 3. ASCII 大小写不敏感子串搜索
        let asciiHits = try await storage.searchFTSTrigram(term: "hopclip", limit: 10)
        XCTAssertEqual(asciiHits.map(\.id), [item1.id])

        // 4. 含双引号、加号、冒号、连字符的特殊查询词不会导致 FTS5 语法报错
        let specialHits = try await storage.searchFTSTrigram(term: "\"C++\"", limit: 10)
        XCTAssertEqual(specialHits.map(\.id), [item3.id])
        let hyphenHits = try await storage.searchFTSTrigram(term: "foo-bar", limit: 10)
        XCTAssertEqual(hyphenHits.map(\.id), [item3.id])

        // 5. 验证 clips_au (AFTER UPDATE OF text_content) 同步触发器
        try await dbManager.dbPool.write { db in
            try db.execute(
                sql: "UPDATE clips SET text_content = ? WHERE id = ?",
                arguments: ["全新更新后的量子计算实验记录", item2.id]
            )
        }
        let oldTermHits = try await storage.searchFTSTrigram(term: "架构设", limit: 10)
        XCTAssertTrue(oldTermHits.isEmpty)
        let newTermHits = try await storage.searchFTSTrigram(term: "量子计算", limit: 10)
        XCTAssertEqual(newTermHits.map(\.id), [item2.id])

        // 6. 验证 clips_ad (AFTER DELETE) 同步触发器
        _ = try await storage.delete(id: item2.id)
        let afterDeleteHits = try await storage.searchFTSTrigram(term: "量子计算", limit: 10)
        XCTAssertTrue(afterDeleteHits.isEmpty)

        // 7. 最终 FTS5 integrity-check 校验完全一致
        try await dbManager.verifyFTSIntegrity()
    }

    // MARK: - 4. Keyset 分页查询（含置顶优先与时间戳并列处理）

    func testKeysetPaginationOrderingAndNoDuplicatesOrSkips() async throws {
        var insertedIDs: [Int64] = []

        // 写入 125 条记录，其中刻意制造相同时间戳（测试 id DESC 决胜键）
        for index in 0..<125 {
            let timestamp = Double(10_000 + (index / 3) * 10)
            let saved = try await storage.save(
                ClipDraft(
                    payload: .text("分页测试条目 #\(index)"),
                    sourceBundleID: index % 2 == 0 ? "com.apple.Safari" : "com.google.Chrome",
                    sourceAppName: index % 2 == 0 ? "Safari" : "Google Chrome",
                    timestamp: timestamp
                )
            )
            insertedIDs.append(saved.item.id)
        }

        // 将 3 条分散在早中晚期的记录设为置顶
        let pinnedIDs: Set<Int64> = [insertedIDs[5], insertedIDs[60], insertedIDs[120]]
        for id in pinnedIDs {
            _ = try await storage.setPinned(id: id, isPinned: true)
        }

        // 逐页拉取（每页 50 条）
        var collected: [ClipListItem] = []
        var cursor: KeysetCursor? = nil
        var pageSizes: [Int] = []

        repeat {
            let page = try await storage.fetchPage(limit: 50, after: cursor)
            pageSizes.append(page.items.count)
            collected.append(contentsOf: page.items)
            cursor = page.nextCursor
            if !page.hasMore {
                XCTAssertNil(page.nextCursor)
                break
            }
        } while true

        XCTAssertEqual(pageSizes, [50, 50, 25])
        XCTAssertEqual(collected.count, 125)
        // 无重复无遗漏
        XCTAssertEqual(Set(collected.map(\.id)).count, 125)

        // 前 3 条必须是全部置顶项，且按 last_used_at DESC, id DESC 排序
        XCTAssertEqual(collected.prefix(3).map(\.id), [insertedIDs[120], insertedIDs[60], insertedIDs[5]])
        XCTAssertTrue(collected.prefix(3).allSatisfy(\.isPinned))
        XCTAssertTrue(collected.dropFirst(3).allSatisfy { !$0.isPinned })

        // 验证整体严格单调递减（is_pinned DESC, last_used_at DESC, id DESC）
        for i in 1..<collected.count {
            let prev = collected[i - 1]
            let curr = collected[i]
            let prevPin = prev.isPinned ? 1 : 0
            let currPin = curr.isPinned ? 1 : 0
            let isOrdered = (prevPin > currPin)
                || (prevPin == currPin && prev.lastUsedAt > curr.lastUsedAt)
                || (prevPin == currPin && prev.lastUsedAt == curr.lastUsedAt && prev.id > curr.id)
            XCTAssertTrue(isOrdered, "第 \(i) 条顺序异常：prev=\(prev.id), curr=\(curr.id)")
        }

        // 同时验证 apps 表去重记录了 2 个来源应用
        let appSources = try await storage.fetchAppSources()
        XCTAssertEqual(appSources.count, 2)
        XCTAssertEqual(Set(appSources.map(\.bundleID)), ["com.apple.Safari", "com.google.Chrome"])
    }

    // MARK: - 5. 超 1MB 文本截断入库、FTS5 可搜与完整原文恢复

    func testOverOneMegabyteTextTruncatesInDBAndPreservesFullBlob() async throws {
        // 构造超过 1MB（约 1.2MB）的中文多字节文本，检验 UTF-8 截断边界安全
        let prefixMarker = "【头部检索标记_阿尔法】"
        let suffixMarker = "【尾部超限标记_欧米伽】"
        // 每个汉字占 3 字节，重复 420,000 次 ≈ 1.26 MB
        let body = String(repeating: "剪贴板测试", count: 84_000)
        let fullText = prefixMarker + body + suffixMarker
        let fullByteCount = fullText.utf8.count
        XCTAssertGreaterThan(fullByteCount, ContentProcessing.maxInlineTextBytes)

        let saved = try await storage.save(
            ClipDraft(
                payload: .text(fullText),
                sourceBundleID: "com.apple.TextEdit",
                sourceAppName: "TextEdit",
                timestamp: 5_000
            )
        )
        XCTAssertEqual(saved.action, .inserted)

        // 1. 数据库内联 text_content 不超过 1MB，且不切坏 UTF-8 多字节字符
        let storedText = try XCTUnwrap(saved.item.textContent)
        XCTAssertLessThanOrEqual(storedText.utf8.count, ContentProcessing.maxInlineTextBytes)
        XCTAssertGreaterThan(storedText.utf8.count, ContentProcessing.maxInlineTextBytes - 16)
        XCTAssertTrue(saved.item.isTextTruncatedInDatabase)

        // 2. byteSize 与 charCount 反映完整原文
        XCTAssertEqual(saved.item.byteSize, fullByteCount)
        XCTAssertEqual(saved.item.charCount, fullText.count)

        // 3. 完整原文存入二级目录 blobs/<ab>/<hash>.txt，可通过 loadFullText 完整还原
        let blobPath = try XCTUnwrap(saved.item.blobPath)
        XCTAssertTrue(blobPath.hasPrefix("\(saved.item.contentHash.prefix(2))/"))
        XCTAssertTrue(blobPath.hasSuffix(".txt"))

        let restoredFullText = try await storage.loadFullText(for: saved.item)
        XCTAssertEqual(restoredFullText, fullText)

        // 4. 前 1MB 内容已进入 FTS5，可直接通过中文子串检索命中
        let prefixHits = try await storage.searchFTSTrigram(term: "头部检索标记", limit: 10)
        XCTAssertEqual(prefixHits.map(\.id), [saved.item.id])

        // 超过 1MB 的尾部内容未入库，因此不在 FTS5 中
        let suffixHits = try await storage.searchFTSTrigram(term: "尾部超限标记", limit: 10)
        XCTAssertTrue(suffixHits.isEmpty)

        // 5. 若该超 1MB 纯文本后续以富文本形式再次复制，升级后仍可同时读回 RTF 与完整 >1MB 纯文本
        let rtfData = Data("{\\rtf1\\ansi large rich text}".utf8)
        let upgraded = try await storage.save(
            ClipDraft(
                payload: .richText(plainText: fullText, rawData: rtfData, format: .rtf),
                timestamp: 6_000
            )
        )
        XCTAssertEqual(upgraded.action, .upgradedToRichText)
        let upgradedRTF = try await storage.loadBlobData(for: upgraded.item)
        let upgradedFullText = try await storage.loadFullText(for: upgraded.item)
        XCTAssertEqual(upgradedRTF, rtfData)
        XCTAssertEqual(upgradedFullText, fullText)

        try await dbManager.verifyFTSIntegrity()
    }

    /// 验证文本摘要折叠多行与空白字符，且上限 200 字符
    func testPreviewTextCollapsesNewlinesAndWhitespace() {
        let raw = "\n   第一行\n\t  第二行\r\n第三行   "
        let preview = ContentProcessing.makePreviewText(from: raw)
        XCTAssertEqual(preview, "第一行 第二行 第三行")

        let longText = String(repeating: "A", count: 500)
        XCTAssertEqual(ContentProcessing.makePreviewText(from: longText).count, 200)
    }
}
