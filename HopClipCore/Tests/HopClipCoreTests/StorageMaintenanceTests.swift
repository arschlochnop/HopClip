// StorageMaintenanceTests.swift
// 阶段 6 单元测试：存储统计、清空（保留/含置顶）、可选清理策略（按天数/按条数均跳过置顶）、RetentionPolicyStore 持久化与流式 JSON 导出

import Foundation
import XCTest
@testable import HopClipCore

final class StorageMaintenanceTests: XCTestCase {
    private var tempDir: URL!
    private var paths: StoragePaths!
    private var dbManager: DatabaseManager!
    private var blobStore: BlobStore!
    private var storage: SQLiteClipStorage!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HopClipMaintenanceTests-\(UUID().uuidString)", isDirectory: true)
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

    func testStorageStatsAndClearAllRespectsPinnedOption() async throws {
        let png1 = try BlobStoreTests.makeSolidPNG(width: 500, height: 300)
        let png2 = try BlobStoreTests.makeSolidPNG(width: 420, height: 240)

        let pinnedImg = try await storage.save(
            ClipDraft(
                payload: .image(pngData: png1, width: 500, height: 300),
                sourceBundleID: "com.apple.Preview",
                sourceAppName: "Preview",
                timestamp: 1_000
            )
        ).item
        _ = try await storage.setPinned(id: pinnedImg.id, isPinned: true)

        let unpinnedImg = try await storage.save(
            ClipDraft(
                payload: .image(pngData: png2, width: 420, height: 240),
                sourceBundleID: "com.google.Chrome",
                sourceAppName: "Chrome",
                timestamp: 2_000
            )
        ).item

        _ = try await storage.save(
            ClipDraft(
                payload: .text("普通文本条目"),
                sourceBundleID: "com.apple.Terminal",
                sourceAppName: "Terminal",
                timestamp: 3_000
            )
        )

        let statsBefore = try await storage.fetchStorageStats()
        XCTAssertEqual(statsBefore.totalCount, 3)
        XCTAssertEqual(statsBefore.pinnedCount, 1)
        XCTAssertGreaterThan(statsBefore.databaseBytes, 0)
        XCTAssertEqual(statsBefore.blobsBytes, UInt64(png1.count + png2.count))
        XCTAssertGreaterThan(statsBefore.thumbnailsBytes, 0)

        // 1) 默认清空：保留置顶项与其 blob/缩略图，移除非置顶项与磁盘文件
        let deletedUnpinned = try await storage.clearAll(includePinned: false)
        XCTAssertEqual(deletedUnpinned, 2)

        let statsAfterPartial = try await storage.fetchStorageStats()
        XCTAssertEqual(statsAfterPartial.totalCount, 1)
        XCTAssertEqual(statsAfterPartial.pinnedCount, 1)
        XCTAssertEqual(statsAfterPartial.blobsBytes, UInt64(png1.count))

        let unpinnedBlobPath = try XCTUnwrap(unpinnedImg.blobPath)
        XCTAssertFalse(FileManager.default.fileExists(atPath: blobStore.blobsDirectoryURL.appendingPathComponent(unpinnedBlobPath).path))
        let pinnedBlobPath = try XCTUnwrap(pinnedImg.blobPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: blobStore.blobsDirectoryURL.appendingPathComponent(pinnedBlobPath).path))

        // apps 表同步移除不再被引用的应用
        let remainingApps = try await storage.fetchAppSources()
        XCTAssertEqual(remainingApps.map(\.bundleID), ["com.apple.Preview"])
        try await dbManager.verifyFTSIntegrity()

        // 2) 勾选“同时删除置顶项”后全部清空
        let deletedRemaining = try await storage.clearAll(includePinned: true)
        XCTAssertEqual(deletedRemaining, 1)

        let statsEmpty = try await storage.fetchStorageStats()
        XCTAssertEqual(statsEmpty.totalCount, 0)
        XCTAssertEqual(statsEmpty.pinnedCount, 0)
        XCTAssertEqual(statsEmpty.blobsBytes, 0)
        XCTAssertEqual(statsEmpty.thumbnailsBytes, 0)
        try await dbManager.verifyFTSIntegrity()
    }

    func testRetentionPolicyByAgeAndCountAlwaysSkipsPinnedItems() async throws {
        let now: TimeInterval = 1_000_000_000
        let day: TimeInterval = 86_400

        // 很旧但已置顶的条目（120 天前）-> 无论按天数还是按条数都必须保留
        let veryOldPinned = try await storage.save(
            ClipDraft(payload: .text("120天前置顶项"), timestamp: now - 120 * day)
        ).item
        _ = try await storage.setPinned(id: veryOldPinned.id, isPinned: true)

        // 2 条超过 30 天的非置顶项
        _ = try await storage.save(ClipDraft(payload: .text("60天前普通项"), timestamp: now - 60 * day))
        _ = try await storage.save(ClipDraft(payload: .text("40天前普通项"), timestamp: now - 40 * day))

        // 5 条最近 10 天内的非置顶项
        var recentIDs: [Int64] = []
        for i in 1...5 {
            let item = try await storage.save(
                ClipDraft(payload: .text("最近第 \(i) 条"), timestamp: now - Double(10 - i) * day)
            ).item
            recentIDs.append(item.id)
        }

        // 关闭状态下不删任何记录
        let disabledDeleted = try await storage.applyRetentionPolicy(.disabled, now: now)
        XCTAssertEqual(disabledDeleted, 0)

        // 启用按保留天数（30 天）+ 按最大非置顶条数（3 条）
        let policy = RetentionPolicy(maxAgeDays: 30, maxItemCount: 3)
        let deleted = try await storage.applyRetentionPolicy(policy, now: now)
        // 应删除 2 条超 30 天 + 2 条超出最大条数的较旧记录 = 共 4 条
        XCTAssertEqual(deleted, 4)

        let page = try await storage.fetchPage(limit: 20, after: nil)
        // 剩余：1 条置顶 + 最新 3 条非置顶（recentIDs[4], recentIDs[3], recentIDs[2]）
        XCTAssertEqual(page.items.map(\.id), [veryOldPinned.id, recentIDs[4], recentIDs[3], recentIDs[2]])
        try await dbManager.verifyFTSIntegrity()
    }

    func testRetentionPolicyStoreDefaultsToDisabledAndPersists() {
        let suiteName = "com.hopclip.retention.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = RetentionPolicyStore(userDefaults: defaults)
        XCTAssertEqual(store.policy, .disabled)
        XCTAssertFalse(store.policy.isEnabled)

        let updated = RetentionPolicy(maxAgeDays: 60, maxItemCount: 50_000)
        store.update(updated)

        let reloaded = RetentionPolicyStore(userDefaults: defaults)
        XCTAssertEqual(reloaded.policy, updated)
        XCTAssertTrue(reloaded.policy.isEnabled)
    }

    func testStreamingJSONExportProducesValidJSONWithRelativeBlobPath() async throws {
        let png = try BlobStoreTests.makeSolidPNG(width: 120, height: 80)

        let imgItem = try await storage.save(
            ClipDraft(
                payload: .image(pngData: png, width: 120, height: 80),
                sourceBundleID: "com.apple.Preview",
                sourceAppName: "Preview",
                timestamp: 100
            )
        ).item

        // 写入 520 条文本（跨越流式导出单批 500 条边界，验证分批逗号拼接正确）
        for i in 0..<520 {
            _ = try await storage.save(
                ClipDraft(
                    payload: .text("流式导出记录 #\(i) \"引号\" & 换行\n第二行"),
                    sourceBundleID: "com.apple.Notes",
                    sourceAppName: "Notes",
                    timestamp: Double(1_000 + i)
                )
            )
        }

        let exportURL = tempDir.appendingPathComponent("export.json")
        let exportedCount = try await storage.exportJSON(to: exportURL)
        XCTAssertEqual(exportedCount, 521)

        let data = try Data(contentsOf: exportURL)
        let decoded = try JSONDecoder().decode([ClipExportRecord].self, from: data)
        XCTAssertEqual(decoded.count, 521)

        // 图片条目仅以相对路径引用 blob，不内嵌二进制数据
        let exportedImage = try XCTUnwrap(decoded.first(where: { $0.id == imgItem.id }))
        XCTAssertEqual(exportedImage.type, ClipType.image.rawValue)
        XCTAssertEqual(exportedImage.blobPath, imgItem.blobPath)
        XCTAssertEqual(exportedImage.thumbnailPath, imgItem.thumbnailPath)
        XCTAssertNil(exportedImage.textContent)
    }
}
