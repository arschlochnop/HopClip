// ClipStorageProtocol.swift
// Storage 层核心协议，便于业务解耦与单元测试

import Foundation

/// 剪贴板历史持久化存储协议（所有异步操作均在后台队列执行，不阻塞主线程）
public protocol ClipStorageProtocol: Sendable {
    /// 保存剪贴板条目（自动处理 SHA-256 去重、纯文本升级为富文本、超 1MB 文本截断落盘、图片缩略图与 apps 表更新）
    func save(_ draft: ClipDraft) async throws -> SaveClipResult

    /// 按主键获取完整条目（供粘贴服务使用）
    func fetchItem(id: Int64) async throws -> ClipItem?

    /// 按主键获取预览用条目（在 SQLite 层通过 SUBSTR 截断 text_content，避免预览 1MB 大文本时整块读入内存）
    func fetchPreviewItem(id: Int64, maxTextChars: Int) async throws -> ClipItem?

    /// 按 content_hash 查询条目
    func fetchItem(byHash hash: String) async throws -> ClipItem?

    /// 读取完整纯文本（1MB 以内直接返回数据库文本；超过 1MB 时从 blobs/ 读取完整原文）
    func loadFullText(for item: ClipItem) async throws -> String?

    /// 读取条目的原始 blob 数据（富文本 RTF/HTML、图片 PNG 或超 1MB 文本）
    func loadBlobData(for item: ClipItem) async throws -> Data?

    /// Keyset 分页查询主列表（排序：is_pinned DESC, last_used_at DESC, id DESC；仅加载轻量摘要字段）
    func fetchPage(limit: Int, after cursor: KeysetCursor?) async throws -> ClipPage

    /// 标记条目被使用（例如从历史粘贴时更新 last_used_at 并使 use_count + 1）
    func markUsed(id: Int64, at timestamp: TimeInterval) async throws -> ClipItem?

    /// 设置或取消置顶状态（不触碰 text_content，因此不会触发 FTS5 索引重写）
    func setPinned(id: Int64, isPinned: Bool) async throws -> ClipItem?

    /// 删除单条记录，并清理关联的 blob 与缩略图文件
    func delete(id: Int64) async throws -> Bool

    /// 获取总条目数
    func totalCount() async throws -> Int

    /// 查询所有已记录的去重来源应用（供 app: 过滤使用）
    func fetchAppSources() async throws -> [AppSource]

    /// 基于 FTS5 trigram 虚拟表的子串搜索（>=3 字符），结果按置顶优先 + last_used_at 倒序返回
    func searchFTSTrigram(term: String, limit: Int) async throws -> [ClipListItem]

    /// 获取存储统计信息（总条数、置顶条数、数据库大小、blobs/thumbnails 磁盘占用）
    func fetchStorageStats() async throws -> StorageStats

    /// 清空历史记录并清理关联磁盘文件（默认保留置顶项，includePinned = true 时一并删除置顶项），返回删除条数
    func clearAll(includePinned: Bool) async throws -> Int

    /// 按可选清理策略执行清理（按保留天数 / 按最大条数，均严格跳过置顶项），返回删除条数
    func applyRetentionPolicy(_ policy: RetentionPolicy, now: TimeInterval) async throws -> Int

    /// 以流式分批方式导出全部历史到 JSON 文件（仅含文本与元数据，blob 以相对路径引用，不占全量内存），返回导出条数
    func exportJSON(to fileURL: URL) async throws -> Int

    /// 拉取待离线 OCR 识别的图片条目（按 id 倒序，优先处理最新截图）
    func fetchPendingOCRImages(limit: Int) async throws -> [ClipItem]

    /// 写入图片离线 OCR 结果并同步更新 FTS5 与 CJK 二元索引
    func updateOCRResult(id: Int64, ocrText: String?, status: OCRStatus) async throws -> ClipItem?

    // MARK: - v0.3.0 别名 / 专属热键 / 标签 / 就地编辑

    /// 更新条目别名与可选专属热键（设置热键时自动置顶并释放旧热键持有者，同时同步 FTS5 / CJK 索引）
    func updateAliasAndShortcut(id: Int64, title: String?, pinShortcut: String?) async throws -> ClipItem?

    /// 按置顶单键热键查找绑定条目（大小写不敏感）
    func fetchItem(byPinShortcut shortcut: String) async throws -> ClipItem?

    /// 获取全部自定义标签（按 sort_order 升序、名称升序）
    func fetchAllTags() async throws -> [ClipTag]

    /// 创建新标签（若同名标签已存在则返回已有标签）
    func createTag(name: String, colorHex: String) async throws -> ClipTag

    /// 更新标签名称与颜色
    func updateTag(id: Int64, name: String, colorHex: String) async throws -> ClipTag?

    /// 删除标签（仅移除标签及关联关系，不删除任何剪贴板历史条目）
    func deleteTag(id: Int64) async throws -> Bool

    /// 批量查询多个条目关联的标签（单条 IN SQL，避免列表 N+1 查询）
    func fetchTags(forClipIDs clipIDs: [Int64]) async throws -> [Int64: [ClipTag]]

    /// 为条目添加或移除指定标签
    func setTagAssigned(clipID: Int64, tagID: Int64, assigned: Bool) async throws

    /// 就地编辑文本条目内容（同步重算哈希/预览/字数、超 1MB blob 管理与 FTS5 / CJK 索引；富文本保存时转为纯文本）
    func updateTextContent(id: Int64, newText: String, timestamp: TimeInterval) async throws -> InlineEditResult

    /// 手动纠错并保存图片 OCR 识别文字（同步更新 FTS5 与 CJK 二元索引）
    func updateOCRText(id: Int64, newOCRText: String?) async throws -> ClipItem?
}

public extension ClipStorageProtocol {
    func applyRetentionPolicy(_ policy: RetentionPolicy) async throws -> Int {
        try await applyRetentionPolicy(policy, now: Date().timeIntervalSince1970)
    }

    func updateTextContent(id: Int64, newText: String) async throws -> InlineEditResult {
        try await updateTextContent(id: id, newText: newText, timestamp: Date().timeIntervalSince1970)
    }
}
