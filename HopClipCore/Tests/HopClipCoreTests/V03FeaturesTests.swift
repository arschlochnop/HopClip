// V03FeaturesTests.swift
// 验证 v0.3.0 核心能力：置顶别名与专属热键、标签 CRUD 与过滤检索、就地编辑与索引同步

import Foundation
import XCTest
@testable import HopClipCore

final class V03FeaturesTests: XCTestCase {
    private var tempDir: URL!
    private var dbManager: DatabaseManager!
    private var blobStore: BlobStore!
    private var storage: SQLiteClipStorage!
    private var searchService: SQLiteSearchService!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HopClipV03Tests-\(UUID().uuidString)", isDirectory: true)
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

    func testAliasAndPinShortcutSearchAndUniquenessTakeover() async throws {
        let first = try await storage.save(ClipDraft(payload: .text("ssh ops@10.0.8.21"))).item
        let second = try await storage.save(ClipDraft(payload: .text("kubectl get pods -A"))).item

        // 给第一条设别名与专属热键 a（自动置顶并转大写 A）
        let updatedFirst = try await storage.updateAliasAndShortcut(id: first.id, title: "生产日志通道", pinShortcut: "a")
        XCTAssertEqual(updatedFirst?.title, "生产日志通道")
        XCTAssertEqual(updatedFirst?.pinShortcut, "A")
        XCTAssertEqual(updatedFirst?.isPinned, true)

        // 搜索别名（trigram >=3 字 & 2 字 CJK & 1 字 LIKE）都能命中第一条
        let p1 = try await searchService.search(query: QueryParser.parse("生产日志"), limit: 20, after: nil)
        XCTAssertEqual(p1.items.map(\.id), [first.id])
        let p2 = try await searchService.search(query: QueryParser.parse("通道"), limit: 20, after: nil)
        XCTAssertEqual(p2.items.map(\.id), [first.id])

        // 按热键查找
        let byKey = try await storage.fetchItem(byPinShortcut: "a")
        XCTAssertEqual(byKey?.id, first.id)

        // 第二条接管同一热键 A，应自动清空第一条热键而不触发唯一约束报错
        let updatedSecond = try await storage.updateAliasAndShortcut(id: second.id, title: "K8s 集群", pinShortcut: "A")
        XCTAssertEqual(updatedSecond?.pinShortcut, "A")
        let refetchedFirst = try await storage.fetchItem(id: first.id)
        XCTAssertNil(refetchedFirst?.pinShortcut)
        XCTAssertEqual(refetchedFirst?.title, "生产日志通道")

        try await dbManager.verifyFTSIntegrity()
    }

    func testTagsCRUDQueryParsingAndFiltering() async throws {
        let work = try await storage.createTag(name: "工作", colorHex: "#38BDF8")
        let cmd = try await storage.createTag(name: "常用命令", colorHex: "#34D399")
        // 同名去重返回已有标签
        let dup = try await storage.createTag(name: "工作", colorHex: "#FFFFFF")
        XCTAssertEqual(dup.id, work.id)

        let c1 = try await storage.save(ClipDraft(payload: .text("git status --short"))).item
        let c2 = try await storage.save(ClipDraft(payload: .text("周报总结文档"))).item

        try await storage.setTagAssigned(clipID: c1.id, tagID: work.id, assigned: true)
        try await storage.setTagAssigned(clipID: c1.id, tagID: cmd.id, assigned: true)
        try await storage.setTagAssigned(clipID: c2.id, tagID: work.id, assigned: true)

        let batch = try await storage.fetchTags(forClipIDs: [c1.id, c2.id])
        XCTAssertEqual(batch[c1.id]?.count, 2)
        XCTAssertEqual(batch[c2.id]?.map(\.name), ["工作"])

        // 解析 tag: 与 # 语法，同时不误把 #3B82F6 颜色值当作标签
        let parsed = QueryParser.parse("tag:工作 #常用命令 #3B82F6 git")
        XCTAssertEqual(parsed.tagFilters, ["工作", "常用命令"])
        XCTAssertEqual(parsed.keywords, ["#3B82F6", "git"])

        // 单标签 & 多标签 AND 过滤
        let workOnly = try await searchService.search(query: QueryParser.parse("#工作"), limit: 20, after: nil)
        XCTAssertEqual(Set(workOnly.items.map(\.id)), Set([c1.id, c2.id]))

        let bothTags = try await searchService.search(query: QueryParser.parse("tag:工作 tag:常用命令"), limit: 20, after: nil)
        XCTAssertEqual(bothTags.items.map(\.id), [c1.id])

        // 删除标签只删关联，不删历史条目
        let deleted = try await storage.deleteTag(id: cmd.id)
        XCTAssertTrue(deleted)
        let stillExists = try await storage.fetchItem(id: c1.id)
        XCTAssertNotNil(stillExists)
        let afterDelete = try await storage.fetchTags(forClipIDs: [c1.id])
        XCTAssertEqual(afterDelete[c1.id]?.map(\.name), ["工作"])
    }

    func testInlineEditUpdatesContentFTSAndDetectsHashConflict() async throws {
        let c1 = try await storage.save(ClipDraft(payload: .text("old_endpoint_alpha"))).item
        let c2 = try await storage.save(ClipDraft(payload: .text("existing_beta_value"))).item

        // 1. 正常就地编辑，旧词不可搜，新词立即可搜（trigram + CJK）
        let editRes = try await storage.updateTextContent(id: c1.id, newText: "new_endpoint_gamma 网关配置")
        guard case .updated(let updated) = editRes else {
            return XCTFail("Expected .updated, got \(editRes)")
        }
        XCTAssertEqual(updated.textContent, "new_endpoint_gamma 网关配置")
        XCTAssertEqual(updated.charCount, "new_endpoint_gamma 网关配置".count)

        let oldHit = try await searchService.search(query: QueryParser.parse("old_endpoint_alpha"), limit: 10, after: nil)
        XCTAssertTrue(oldHit.items.isEmpty)
        let newHit = try await searchService.search(query: QueryParser.parse("网关"), limit: 10, after: nil)
        XCTAssertEqual(newHit.items.map(\.id), [c1.id])

        // 2. 编辑为另一条已存在内容时，返回 .duplicateConflict 而不是抛 UNIQUE 异常
        let conflictRes = try await storage.updateTextContent(id: c1.id, newText: "existing_beta_value")
        guard case .duplicateConflict(let existing) = conflictRes else {
            return XCTFail("Expected .duplicateConflict, got \(conflictRes)")
        }
        XCTAssertEqual(existing.id, c2.id)

        // 3. 富文本就地编辑后安全转为纯文本并清理旧 RTF blob
        let rich = try await storage.save(ClipDraft(
            payload: .richText(plainText: "styled hello", rawData: Data("{\\rtf1 hello}".utf8), format: .rtf)
        )).item
        let richEdit = try await storage.updateTextContent(id: rich.id, newText: "edited plain hello")
        guard case .updated(let converted) = richEdit else {
            return XCTFail("Expected .updated for rich text conversion")
        }
        XCTAssertEqual(converted.type, .text)
        XCTAssertNil(converted.richFormat)
        XCTAssertNil(converted.blobPath)

        try await dbManager.verifyFTSIntegrity()
    }
}
