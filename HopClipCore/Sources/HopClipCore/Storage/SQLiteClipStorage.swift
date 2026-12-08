// SQLiteClipStorage.swift
// Storage 层 SQLite + BlobStore 实现（后台队列、SHA-256 去重、纯文本升级富文本、超 1MB 截断、Keyset 分页）

import Foundation
import GRDB

/// 基于 GRDB DatabasePool 与 BlobStore 的剪贴板存储实现
public final class SQLiteClipStorage: ClipStorageProtocol, Sendable {
    private let databaseManager: DatabaseManager
    private let blobStore: any BlobStoreProtocol
    private let maxInlineTextBytes: Int

    /// 初始化存储实现
    /// - Parameters:
    ///   - databaseManager: 数据库管理器（WAL 模式）
    ///   - blobStore: 大对象与缩略图存储器
    ///   - maxInlineTextBytes: 文本内联入库上限，默认 1MB（可在测试中覆盖）
    public init(
        databaseManager: DatabaseManager,
        blobStore: any BlobStoreProtocol,
        maxInlineTextBytes: Int = ContentProcessing.maxInlineTextBytes
    ) {
        self.databaseManager = databaseManager
        self.blobStore = blobStore
        self.maxInlineTextBytes = maxInlineTextBytes
    }

    // MARK: - 写入与去重

    public func save(_ draft: ClipDraft) async throws -> SaveClipResult {
        let hash = ContentProcessing.contentHash(for: draft.payload)

        // 先做一次快速只读查重，避免重复图片/富文本在锁外做无谓的磁盘写入或缩略图生成
        let existingHint = try await databaseManager.dbPool.read { db in
            try ClipItem.fetchOne(
                db,
                sql: "SELECT * FROM clips WHERE content_hash = ?",
                arguments: [hash]
            )
        }

        let needsArtifactPreparation: Bool
        if let existingHint {
            if case .richText = draft.payload, existingHint.type == .text {
                needsArtifactPreparation = true
            } else {
                needsArtifactPreparation = false
            }
        } else {
            needsArtifactPreparation = true
        }

        let prepared: PreparedArtifact? = needsArtifactPreparation
            ? try prepareWriteArtifact(for: draft, hash: hash)
            : nil

        // 数据库写入在 GRDB 后台串行写队列执行，绝不阻塞主线程
        return try await databaseManager.dbPool.write { db in
            // 1. 在写事务内再次按 content_hash 查重（防止并发竞态）
            if let existing = try ClipItem.fetchOne(
                db,
                sql: "SELECT * FROM clips WHERE content_hash = ?",
                arguments: [hash]
            ) {
                let effectivePrepared: PreparedArtifact?
                if existing.type == .text, case .richText = draft.payload {
                    effectivePrepared = try prepared ?? self.prepareWriteArtifact(for: draft, hash: hash)
                } else {
                    effectivePrepared = nil
                }
                return try self.handleDuplicate(
                    db: db,
                    existing: existing,
                    draft: draft,
                    prepared: effectivePrepared
                )
            }

            // 2. 若写锁前刚被删除导致 prepared 为空，兜底构造产物
            let artifact = try prepared ?? self.prepareWriteArtifact(for: draft, hash: hash)

            // 3. 新记录插入 clips（自动触发 clips_ai 同步 clips_fts）
            try db.execute(
                sql: """
                    INSERT INTO clips (
                        type, text_content, preview_text, content_hash,
                        source_bundle_id, source_app_name,
                        created_at, last_used_at, use_count, is_pinned,
                        byte_size, char_count, blob_path, rich_format,
                        thumbnail_path, image_width, image_height
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 1, 0, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    artifact.type.rawValue,
                    artifact.textContent,
                    artifact.previewText,
                    hash,
                    draft.sourceBundleID,
                    draft.sourceAppName,
                    draft.timestamp,
                    draft.timestamp,
                    artifact.byteSize,
                    artifact.charCount,
                    artifact.blobPath,
                    artifact.richFormat?.rawValue,
                    artifact.thumbnailPath,
                    artifact.imageWidth,
                    artifact.imageHeight
                ]
            )
            let insertedID = db.lastInsertedRowID

            // 3b. 同步写入 v2 CJK 二元切分索引（供 2 字中文毫秒级检索）
            if !artifact.cjkBigramTokens.isEmpty {
                try db.execute(
                    sql: "INSERT INTO clips_cjk_fts(rowid, cjk_tokens) VALUES (?, ?)",
                    arguments: [insertedID, artifact.cjkBigramTokens]
                )
            }

            // 4. 记录去重来源应用到 apps 表（加速 app: 子串过滤）
            try self.upsertAppSourceIfNeeded(
                db: db,
                bundleID: draft.sourceBundleID,
                appName: draft.sourceAppName,
                timestamp: draft.timestamp
            )

            let saved = try ClipItem.fetchOne(
                db,
                sql: "SELECT * FROM clips WHERE id = ?",
                arguments: [insertedID]
            )!
            return SaveClipResult(item: saved, action: .inserted)
        }
    }

    // MARK: - 读取与完整内容加载

    public func fetchItem(id: Int64) async throws -> ClipItem? {
        try await databaseManager.dbPool.read { db in
            try ClipItem.fetchOne(db, sql: "SELECT * FROM clips WHERE id = ?", arguments: [id])
        }
    }

    public func fetchPreviewItem(id: Int64, maxTextChars: Int) async throws -> ClipItem? {
        let fetchChars = max(1, maxTextChars) + 1
        return try await databaseManager.dbPool.read { db in
            try ClipItem.fetchOne(
                db,
                sql: """
                    SELECT
                        id, type,
                        CASE WHEN text_content IS NULL THEN NULL ELSE SUBSTR(text_content, 1, ?) END AS text_content,
                        preview_text, content_hash, source_bundle_id, source_app_name,
                        created_at, last_used_at, use_count, is_pinned,
                        byte_size, char_count, blob_path, rich_format,
                        thumbnail_path, image_width, image_height,
                        title, ocr_text, ocr_status, pin_shortcut
                    FROM clips
                    WHERE id = ?
                    """,
                arguments: [fetchChars, id]
            )
        }
    }

    public func fetchItem(byHash hash: String) async throws -> ClipItem? {
        try await databaseManager.dbPool.read { db in
            try ClipItem.fetchOne(db, sql: "SELECT * FROM clips WHERE content_hash = ?", arguments: [hash])
        }
    }

    public func loadFullText(for item: ClipItem) async throws -> String? {
        switch item.type {
        case .text:
            // 超 1MB 文本完整原文存在 blob_path 对应的 .txt 文件中
            if let blobPath = item.blobPath {
                let data = try blobStore.loadBlob(relativePath: blobPath)
                return String(data: data, encoding: .utf8) ?? item.textContent
            }
            return item.textContent

        case .richText:
            // 若富文本纯文本部分也超过 1MB，会额外落盘同名 .txt 伴随文件
            if item.isTextTruncatedInDatabase,
               let fullTextPath = blobStore.existingBlobPath(hash: item.contentHash, fileExtension: "txt") {
                let data = try blobStore.loadBlob(relativePath: fullTextPath)
                return String(data: data, encoding: .utf8) ?? item.textContent
            }
            return item.textContent

        case .file:
            return item.textContent

        case .image:
            return nil
        }
    }

    public func loadBlobData(for item: ClipItem) async throws -> Data? {
        guard let blobPath = item.blobPath else {
            return nil
        }
        return try blobStore.loadBlob(relativePath: blobPath)
    }

    // MARK: - Keyset 分页查询

    public func fetchPage(limit: Int = 50, after cursor: KeysetCursor? = nil) async throws -> ClipPage {
        let safeLimit = max(1, limit)
        let fetchLimit = safeLimit + 1

        return try await databaseManager.dbPool.read { db in
            let rows: [ClipListItem]
            if let cursor {
                // 使用与 idx_clips_list_order(is_pinned DESC, last_used_at DESC, id DESC) 对齐的 Keyset 条件
                let pinnedValue = cursor.isPinned ? 1 : 0
                rows = try ClipListItem.fetchAll(
                    db,
                    sql: """
                        SELECT \(ClipListItem.selectColumnSQL)
                        FROM clips
                        WHERE (is_pinned, last_used_at, id) < (?, ?, ?)
                        ORDER BY is_pinned DESC, last_used_at DESC, id DESC
                        LIMIT ?
                        """,
                    arguments: [pinnedValue, cursor.lastUsedAt, cursor.id, fetchLimit]
                )
            } else {
                rows = try ClipListItem.fetchAll(
                    db,
                    sql: """
                        SELECT \(ClipListItem.selectColumnSQL)
                        FROM clips
                        ORDER BY is_pinned DESC, last_used_at DESC, id DESC
                        LIMIT ?
                        """,
                    arguments: [fetchLimit]
                )
            }

            let hasMore = rows.count > safeLimit
            let pageItems = hasMore ? Array(rows.prefix(safeLimit)) : rows
            let nextCursor = hasMore ? pageItems.last?.keysetCursor : nil
            return ClipPage(items: pageItems, nextCursor: nextCursor, hasMore: hasMore)
        }
    }

    // MARK: - 更新与删除

    public func markUsed(id: Int64, at timestamp: TimeInterval = Date().timeIntervalSince1970) async throws -> ClipItem? {
        try await databaseManager.dbPool.write { db in
            // 仅更新 last_used_at 与 use_count，不触发 clips_au (OF text_content)
            try db.execute(
                sql: """
                    UPDATE clips
                    SET last_used_at = ?, use_count = use_count + 1
                    WHERE id = ?
                    """,
                arguments: [timestamp, id]
            )
            return try ClipItem.fetchOne(db, sql: "SELECT * FROM clips WHERE id = ?", arguments: [id])
        }
    }

    public func setPinned(id: Int64, isPinned: Bool) async throws -> ClipItem? {
        try await databaseManager.dbPool.write { db in
            // 仅更新 is_pinned，不触发 clips_au (OF title, text_content, ocr_text)
            try db.execute(
                sql: "UPDATE clips SET is_pinned = ? WHERE id = ?",
                arguments: [isPinned ? 1 : 0, id]
            )
            return try ClipItem.fetchOne(db, sql: "SELECT * FROM clips WHERE id = ?", arguments: [id])
        }
    }

    public func fetchPendingOCRImages(limit: Int = 20) async throws -> [ClipItem] {
        let safeLimit = max(1, limit)
        return try await databaseManager.dbPool.read { db in
            try ClipItem.fetchAll(
                db,
                sql: """
                    SELECT *
                    FROM clips
                    WHERE type = 'image' AND ocr_status = 0
                    ORDER BY id DESC
                    LIMIT ?
                    """,
                arguments: [safeLimit]
            )
        }
    }

    public func updateOCRResult(
        id: Int64,
        ocrText: String?,
        status: OCRStatus
    ) async throws -> ClipItem? {
        let normalizedText: String? = {
            guard let raw = ocrText?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                return nil
            }
            return ContentProcessing.truncateUTF8(raw, maxBytes: maxInlineTextBytes).text
        }()

        return try await databaseManager.dbPool.write { db in
            guard let existing = try ClipItem.fetchOne(
                db,
                sql: "SELECT * FROM clips WHERE id = ?",
                arguments: [id]
            ) else {
                return nil
            }

            // 更新 ocr_text 与 ocr_status（clips_au 触发器自动同步 3 列 clips_fts）
            try db.execute(
                sql: "UPDATE clips SET ocr_text = ?, ocr_status = ? WHERE id = ?",
                arguments: [normalizedText, status.rawValue, id]
            )

            // 同步更新 clips_cjk_fts（聚合 title + text_content + ocr_text 的 CJK 二元组）
            try self.refreshCJKBigramIndex(
                db: db,
                id: id,
                title: existing.title,
                textContent: existing.textContent,
                ocrText: normalizedText
            )

            return try ClipItem.fetchOne(db, sql: "SELECT * FROM clips WHERE id = ?", arguments: [id])
        }
    }

    /// 重建单条记录的 CJK 二元索引（覆盖 title + text_content + ocr_text）
    private func refreshCJKBigramIndex(
        db: Database,
        id: Int64,
        title: String?,
        textContent: String?,
        ocrText: String?
    ) throws {
        try db.execute(sql: "DELETE FROM clips_cjk_fts WHERE rowid = ?", arguments: [id])
        let combined = [title, textContent, ocrText]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let tokens = CJKTokenizer.bigramDocument(from: combined)
        if !tokens.isEmpty {
            try db.execute(
                sql: "INSERT INTO clips_cjk_fts(rowid, cjk_tokens) VALUES (?, ?)",
                arguments: [id, tokens]
            )
        }
    }

    // MARK: - v0.3.0 别名 / 专属热键 / 标签 / 就地编辑

    public func updateAliasAndShortcut(
        id: Int64,
        title: String?,
        pinShortcut: String?
    ) async throws -> ClipItem? {
        let normalizedTitle: String? = {
            guard let raw = title?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                return nil
            }
            return String(raw.prefix(120))
        }()

        let normalizedShortcut: String? = {
            guard let raw = pinShortcut?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let first = raw.first,
                  first.isASCII && (first.isLetter || first.isNumber) else {
                return nil
            }
            return String(first).uppercased()
        }()

        return try await databaseManager.dbPool.write { db in
            guard let existing = try ClipItem.fetchOne(
                db,
                sql: "SELECT * FROM clips WHERE id = ?",
                arguments: [id]
            ) else {
                return nil
            }

            // 若设置了专属单键，先清除可能占用同一热键的其他条目，并确保当前条目置顶
            if let shortcut = normalizedShortcut {
                try db.execute(
                    sql: "UPDATE clips SET pin_shortcut = NULL WHERE pin_shortcut = ? AND id != ?",
                    arguments: [shortcut, id]
                )
            }

            let nextPinned = normalizedShortcut != nil ? true : existing.isPinned
            try db.execute(
                sql: "UPDATE clips SET title = ?, pin_shortcut = ?, is_pinned = ? WHERE id = ?",
                arguments: [normalizedTitle, normalizedShortcut, nextPinned ? 1 : 0, id]
            )

            try self.refreshCJKBigramIndex(
                db: db,
                id: id,
                title: normalizedTitle,
                textContent: existing.textContent,
                ocrText: existing.ocrText
            )

            return try ClipItem.fetchOne(db, sql: "SELECT * FROM clips WHERE id = ?", arguments: [id])
        }
    }

    public func fetchItem(byPinShortcut shortcut: String) async throws -> ClipItem? {
        let trimmed = shortcut.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, first.isASCII && (first.isLetter || first.isNumber) else {
            return nil
        }
        let normalized = String(first).uppercased()
        return try await databaseManager.dbPool.read { db in
            try ClipItem.fetchOne(
                db,
                sql: "SELECT * FROM clips WHERE pin_shortcut = ? AND is_pinned = 1 LIMIT 1",
                arguments: [normalized]
            )
        }
    }

    public func fetchAllTags() async throws -> [ClipTag] {
        try await databaseManager.dbPool.read { db in
            try ClipTag.fetchAll(
                db,
                sql: "SELECT * FROM tags ORDER BY sort_order ASC, LOWER(name) ASC, id ASC"
            )
        }
    }

    public func createTag(name: String, colorHex: String) async throws -> ClipTag {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = trimmed.isEmpty ? "未命名标签" : String(trimmed.prefix(40))
        let safeColor = colorHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ClipTag.presetColors[0]
            : colorHex
        let now = Date().timeIntervalSince1970

        return try await databaseManager.dbPool.write { db in
            if let existing = try ClipTag.fetchOne(
                db,
                sql: "SELECT * FROM tags WHERE LOWER(name) = LOWER(?) LIMIT 1",
                arguments: [safeName]
            ) {
                return existing
            }

            let nextOrder = (try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(sort_order), -1) + 1 FROM tags")) ?? 0
            try db.execute(
                sql: "INSERT INTO tags (name, color, sort_order, created_at) VALUES (?, ?, ?, ?)",
                arguments: [safeName, safeColor, nextOrder, now]
            )
            let insertedID = db.lastInsertedRowID
            return try ClipTag.fetchOne(db, sql: "SELECT * FROM tags WHERE id = ?", arguments: [insertedID])!
        }
    }

    public func updateTag(id: Int64, name: String, colorHex: String) async throws -> ClipTag? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let safeName = String(trimmed.prefix(40))

        return try await databaseManager.dbPool.write { db in
            guard try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tags WHERE id = ?", arguments: [id]) ?? 0 > 0 else {
                return nil
            }
            try db.execute(
                sql: "UPDATE tags SET name = ?, color = ? WHERE id = ?",
                arguments: [safeName, colorHex, id]
            )
            return try ClipTag.fetchOne(db, sql: "SELECT * FROM tags WHERE id = ?", arguments: [id])
        }
    }

    public func deleteTag(id: Int64) async throws -> Bool {
        try await databaseManager.dbPool.write { db in
            try db.execute(sql: "DELETE FROM tags WHERE id = ?", arguments: [id])
            return db.changesCount > 0
        }
    }

    public func fetchTags(forClipIDs clipIDs: [Int64]) async throws -> [Int64: [ClipTag]] {
        guard !clipIDs.isEmpty else { return [:] }
        let uniqueIDs = Array(Set(clipIDs))
        let placeholders = Array(repeating: "?", count: uniqueIDs.count).joined(separator: ", ")
        let args = StatementArguments(uniqueIDs)

        return try await databaseManager.dbPool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT ct.clip_id, t.id, t.name, t.color, t.icon, t.sort_order, t.created_at
                    FROM clip_tags ct
                    JOIN tags t ON t.id = ct.tag_id
                    WHERE ct.clip_id IN (\(placeholders))
                    ORDER BY t.sort_order ASC, LOWER(t.name) ASC
                    """,
                arguments: args
            )
            var result: [Int64: [ClipTag]] = [:]
            for row in rows {
                guard let clipID: Int64 = row["clip_id"] else { continue }
                let tag = ClipTag(
                    id: row["id"],
                    name: row["name"],
                    colorHex: row["color"],
                    icon: row["icon"],
                    sortOrder: row["sort_order"],
                    createdAt: row["created_at"]
                )
                result[clipID, default: []].append(tag)
            }
            return result
        }
    }

    public func setTagAssigned(clipID: Int64, tagID: Int64, assigned: Bool) async throws {
        try await databaseManager.dbPool.write { db in
            if assigned {
                try db.execute(
                    sql: "INSERT OR IGNORE INTO clip_tags (tag_id, clip_id) VALUES (?, ?)",
                    arguments: [tagID, clipID]
                )
            } else {
                try db.execute(
                    sql: "DELETE FROM clip_tags WHERE tag_id = ? AND clip_id = ?",
                    arguments: [tagID, clipID]
                )
            }
        }
    }

    public func updateTextContent(
        id: Int64,
        newText: String,
        timestamp: TimeInterval
    ) async throws -> InlineEditResult {
        let newHash = ContentProcessing.contentHash(for: .text(newText))
        let newByteSize = newText.utf8.count
        let newCharCount = newText.count
        let newPreview = ContentProcessing.makePreviewText(from: newText)
        let truncated = ContentProcessing.truncateUTF8(newText, maxBytes: maxInlineTextBytes)

        // 若新文本超过 1MB，先在锁外写入新 blob
        let newBlobPath: String? = truncated.wasTruncated
            ? try blobStore.saveBlob(data: Data(newText.utf8), hash: newHash, fileExtension: "txt")
            : nil

        let (result, oldBlobToDelete, oldCompanionTxtToDelete): (InlineEditResult, String?, String?) = try await databaseManager.dbPool.write { db in
            guard let existing = try ClipItem.fetchOne(
                db,
                sql: "SELECT * FROM clips WHERE id = ?",
                arguments: [id]
            ) else {
                return (.notFound, nil, nil)
            }

            guard existing.type == .text || existing.type == .richText else {
                return (.notFound, nil, nil)
            }

            // 检查是否与其他历史记录的 content_hash 冲突
            if let conflict = try ClipItem.fetchOne(
                db,
                sql: "SELECT * FROM clips WHERE content_hash = ? AND id != ? LIMIT 1",
                arguments: [newHash, id]
            ) {
                return (.duplicateConflict(existingItem: conflict), nil, nil)
            }

            // 记录需要清理的旧 blob（旧超 1MB 文本或旧富文本 RTF/HTML）
            let blobToClean: String? = (existing.blobPath != newBlobPath) ? existing.blobPath : nil
            let companionToClean: String? = {
                guard existing.type == .richText,
                      let companion = self.blobStore.existingBlobPath(hash: existing.contentHash, fileExtension: "txt"),
                      companion != newBlobPath else {
                    return nil
                }
                return companion
            }()

            // 富文本就地编辑后统一规范为纯文本
            try db.execute(
                sql: """
                    UPDATE clips
                    SET type = ?,
                        text_content = ?,
                        preview_text = ?,
                        content_hash = ?,
                        byte_size = ?,
                        char_count = ?,
                        blob_path = ?,
                        rich_format = NULL,
                        last_used_at = ?
                    WHERE id = ?
                    """,
                arguments: [
                    ClipType.text.rawValue,
                    truncated.text,
                    newPreview,
                    newHash,
                    newByteSize,
                    newCharCount,
                    newBlobPath,
                    timestamp,
                    id
                ]
            )

            try self.refreshCJKBigramIndex(
                db: db,
                id: id,
                title: existing.title,
                textContent: truncated.text,
                ocrText: existing.ocrText
            )

            let updated = try ClipItem.fetchOne(db, sql: "SELECT * FROM clips WHERE id = ?", arguments: [id])!
            return (.updated(updated), blobToClean, companionToClean)
        }

        if case .updated = result {
            if let oldBlobToDelete {
                try? blobStore.deleteBlob(relativePath: oldBlobToDelete)
            }
            if let oldCompanionTxtToDelete {
                try? blobStore.deleteBlob(relativePath: oldCompanionTxtToDelete)
            }
        } else if let newBlobPath {
            // 若未更新（如冲突），仅在无其他条目引用该新路径时清理刚写的临时文件
            let stillReferenced = try? await databaseManager.dbPool.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM clips WHERE blob_path = ?", arguments: [newBlobPath]) ?? 0 > 0
            }
            if stillReferenced == false {
                try? blobStore.deleteBlob(relativePath: newBlobPath)
            }
        }

        return result
    }

    public func updateOCRText(id: Int64, newOCRText: String?) async throws -> ClipItem? {
        let trimmed = newOCRText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let status: OCRStatus = (trimmed?.isEmpty == false) ? .completed : .emptyOrFailed
        return try await updateOCRResult(id: id, ocrText: trimmed, status: status)
    }

    public func delete(id: Int64) async throws -> Bool {
        let deletedItem: ClipItem? = try await databaseManager.dbPool.write { db in
            guard let item = try ClipItem.fetchOne(
                db,
                sql: "SELECT * FROM clips WHERE id = ?",
                arguments: [id]
            ) else {
                return nil
            }
            // 删除主表记录（自动触发 clips_ad 清理 clips_fts）
            try db.execute(sql: "DELETE FROM clips WHERE id = ?", arguments: [id])
            return item
        }

        guard let item = deletedItem else {
            return false
        }

        // 清理关联磁盘文件（content_hash 唯一，因此该记录对应的 blob/缩略图无其他引用）
        if let blobPath = item.blobPath {
            try? blobStore.deleteBlob(relativePath: blobPath)
        }
        if let thumbnailPath = item.thumbnailPath {
            try? blobStore.deleteThumbnail(relativePath: thumbnailPath)
        }
        // 若曾是超 1MB 文本升级为富文本，一并清理伴随的 .txt 原文文件
        if item.type == .richText,
           let companionTextPath = blobStore.existingBlobPath(hash: item.contentHash, fileExtension: "txt") {
            try? blobStore.deleteBlob(relativePath: companionTextPath)
        }
        return true
    }

    // MARK: - 统计、来源应用与 FTS5 检索基础能力

    public func totalCount() async throws -> Int {
        try await databaseManager.dbPool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM clips") ?? 0
        }
    }

    public func fetchAppSources() async throws -> [AppSource] {
        try await databaseManager.dbPool.read { db in
            try AppSource.fetchAll(db, sql: "SELECT bundle_id, app_name, last_seen_at FROM apps ORDER BY last_seen_at DESC")
        }
    }

    public func searchFTSTrigram(term: String, limit: Int = 50) async throws -> [ClipListItem] {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let escaped = ContentProcessing.escapeFTS5Term(trimmed)
        let safeLimit = max(1, limit)

        return try await databaseManager.dbPool.read { db in
            // 排序严格遵循规格：置顶优先 + last_used_at 倒序，不使用 bm25
            try ClipListItem.fetchAll(
                db,
                sql: """
                    SELECT \(ClipListItem.aliasedSelectColumnSQL("c"))
                    FROM clips_fts f
                    JOIN clips c ON c.id = f.rowid
                    WHERE clips_fts MATCH ?
                    ORDER BY c.is_pinned DESC, c.last_used_at DESC, c.id DESC
                    LIMIT ?
                    """,
                arguments: [escaped, safeLimit]
            )
        }
    }

    // MARK: - 存储统计、清空、可选清理策略与流式 JSON 导出

    public func fetchStorageStats() async throws -> StorageStats {
        let counts: (total: Int, pinned: Int) = try await databaseManager.dbPool.read { db in
            let row = try Row.fetchOne(
                db,
                sql: "SELECT COUNT(*) AS total, COALESCE(SUM(CASE WHEN is_pinned = 1 THEN 1 ELSE 0 END), 0) AS pinned FROM clips"
            )
            let total: Int = row?["total"] ?? 0
            let pinned: Int = row?["pinned"] ?? 0
            return (total, pinned)
        }

        let dbManager = self.databaseManager
        let store = self.blobStore
        let diskSizes: (UInt64, UInt64, UInt64) = try await Task.detached(priority: .utility) {
            let dbBytes = dbManager.databaseFilesByteSize()
            let blobsBytes = try store.totalBlobsByteSize()
            let thumbsBytes = try store.totalThumbnailsByteSize()
            return (dbBytes, blobsBytes, thumbsBytes)
        }.value

        return StorageStats(
            totalCount: counts.total,
            pinnedCount: counts.pinned,
            databaseBytes: diskSizes.0,
            blobsBytes: diskSizes.1,
            thumbnailsBytes: diskSizes.2
        )
    }

    public func clearAll(includePinned: Bool) async throws -> Int {
        let batchSize = 1_000
        var totalDeleted = 0

        // 分批删除，防止大规模清空时一次性占用过多内存并保持 FTS5 触发器同步
        while true {
            let deletedBatch: [CleanupTarget] = try await databaseManager.dbPool.write { db in
                let selectSQL = includePinned
                    ? "SELECT id, type, content_hash, blob_path, thumbnail_path FROM clips LIMIT ?"
                    : "SELECT id, type, content_hash, blob_path, thumbnail_path FROM clips WHERE is_pinned = 0 LIMIT ?"
                let targets = try CleanupTarget.fetchAll(db, sql: selectSQL, arguments: [batchSize])
                guard !targets.isEmpty else { return [] }

                let placeholders = Array(repeating: "?", count: targets.count).joined(separator: ", ")
                let ids: [any DatabaseValueConvertible] = targets.map(\.id)
                try db.execute(
                    sql: "DELETE FROM clips WHERE id IN (\(placeholders))",
                    arguments: StatementArguments(ids)
                )
                return targets
            }

            if deletedBatch.isEmpty {
                break
            }
            cleanupDiskFiles(for: deletedBatch)
            totalDeleted += deletedBatch.count
        }

        // 同步清理已无引用的来源应用并回收 WAL 文件空间
        if totalDeleted > 0 {
            try await databaseManager.dbPool.write { db in
                try db.execute(sql: """
                    DELETE FROM apps
                    WHERE bundle_id NOT IN (
                        SELECT DISTINCT source_bundle_id FROM clips WHERE source_bundle_id IS NOT NULL
                    )
                    """)
            }
            try? await databaseManager.dbPool.writeWithoutTransaction { db in
                try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE);")
            }
        }

        return totalDeleted
    }

    public func applyRetentionPolicy(_ policy: RetentionPolicy, now: TimeInterval) async throws -> Int {
        guard policy.isEnabled else { return 0 }

        let batchSize = 1_000
        var totalDeleted = 0

        // 1. 按保留天数清理（严格跳过置顶项）
        if let maxAgeDays = policy.maxAgeDays {
            let cutoff = now - Double(maxAgeDays) * 86_400.0
            while true {
                let batch: [CleanupTarget] = try await databaseManager.dbPool.write { db in
                    let targets = try CleanupTarget.fetchAll(
                        db,
                        sql: """
                            SELECT id, type, content_hash, blob_path, thumbnail_path
                            FROM clips
                            WHERE is_pinned = 0 AND last_used_at < ?
                            LIMIT ?
                            """,
                        arguments: [cutoff, batchSize]
                    )
                    guard !targets.isEmpty else { return [] }

                    let placeholders = Array(repeating: "?", count: targets.count).joined(separator: ", ")
                    let ids: [any DatabaseValueConvertible] = targets.map(\.id)
                    try db.execute(
                        sql: "DELETE FROM clips WHERE id IN (\(placeholders))",
                        arguments: StatementArguments(ids)
                    )
                    return targets
                }

                if batch.isEmpty { break }
                cleanupDiskFiles(for: batch)
                totalDeleted += batch.count
            }
        }

        // 2. 按最大非置顶条数清理（严格跳过置顶项，优先淘汰最久未使用的非置顶条目）
        if let maxItemCount = policy.maxItemCount {
            while true {
                let unpinnedCount: Int = try await databaseManager.dbPool.read { db in
                    try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM clips WHERE is_pinned = 0") ?? 0
                }
                let excess = unpinnedCount - maxItemCount
                guard excess > 0 else { break }

                let toDeleteCount = min(excess, batchSize)
                let batch: [CleanupTarget] = try await databaseManager.dbPool.write { db in
                    let targets = try CleanupTarget.fetchAll(
                        db,
                        sql: """
                            SELECT id, type, content_hash, blob_path, thumbnail_path
                            FROM clips
                            WHERE is_pinned = 0
                            ORDER BY last_used_at ASC, id ASC
                            LIMIT ?
                            """,
                        arguments: [toDeleteCount]
                    )
                    guard !targets.isEmpty else { return [] }

                    let placeholders = Array(repeating: "?", count: targets.count).joined(separator: ", ")
                    let ids: [any DatabaseValueConvertible] = targets.map(\.id)
                    try db.execute(
                        sql: "DELETE FROM clips WHERE id IN (\(placeholders))",
                        arguments: StatementArguments(ids)
                    )
                    return targets
                }

                if batch.isEmpty { break }
                cleanupDiskFiles(for: batch)
                totalDeleted += batch.count
            }
        }

        return totalDeleted
    }

    public func exportJSON(to fileURL: URL) async throws -> Int {
        let dbPool = self.databaseManager.dbPool

        // 流式分批写入 JSON 数组（每批 500 条），即使导出百万条也不加载全量数据到内存
        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let parentDir = fileURL.deletingLastPathComponent()
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

            if fm.fileExists(atPath: fileURL.path) {
                try fm.removeItem(at: fileURL)
            }
            fm.createFile(atPath: fileURL.path, contents: nil)

            let handle = try FileHandle(forWritingTo: fileURL)
            defer {
                try? handle.close()
            }

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]

            try handle.write(contentsOf: Data("[\n".utf8))

            let batchSize = 500
            var cursor: KeysetCursor? = nil
            var exportedCount = 0
            let separatorData = Data(",\n".utf8)

            while true {
                let currentCursor = cursor
                let items: [ClipItem] = try await dbPool.read { db in
                    if let currentCursor {
                        return try ClipItem.fetchAll(
                            db,
                            sql: """
                                SELECT * FROM clips
                                WHERE (is_pinned, last_used_at, id) < (?, ?, ?)
                                ORDER BY is_pinned DESC, last_used_at DESC, id DESC
                                LIMIT ?
                                """,
                            arguments: [currentCursor.isPinned ? 1 : 0, currentCursor.lastUsedAt, currentCursor.id, batchSize]
                        )
                    } else {
                        return try ClipItem.fetchAll(
                            db,
                            sql: """
                                SELECT * FROM clips
                                ORDER BY is_pinned DESC, last_used_at DESC, id DESC
                                LIMIT ?
                                """,
                            arguments: [batchSize]
                        )
                    }
                }

                if items.isEmpty {
                    break
                }

                var chunkBuffer = Data()
                for item in items {
                    if exportedCount > 0 {
                        chunkBuffer.append(separatorData)
                    }
                    let record = ClipExportRecord(from: item)
                    let encoded = try encoder.encode(record)
                    chunkBuffer.append(encoded)
                    exportedCount += 1
                }
                try handle.write(contentsOf: chunkBuffer)

                if items.count < batchSize {
                    break
                }
                if let last = items.last {
                    cursor = KeysetCursor(isPinned: last.isPinned, lastUsedAt: last.lastUsedAt, id: last.id)
                }
            }

            try handle.write(contentsOf: Data("\n]\n".utf8))
            return exportedCount
        }.value
    }

    private struct CleanupTarget: Decodable, FetchableRecord {
        let id: Int64
        let type: String
        let contentHash: String
        let blobPath: String?
        let thumbnailPath: String?

        enum CodingKeys: String, CodingKey {
            case id
            case type
            case contentHash = "content_hash"
            case blobPath = "blob_path"
            case thumbnailPath = "thumbnail_path"
        }
    }

    private func cleanupDiskFiles(for targets: [CleanupTarget]) {
        for target in targets {
            if let blobPath = target.blobPath {
                try? blobStore.deleteBlob(relativePath: blobPath)
            }
            if let thumbnailPath = target.thumbnailPath {
                try? blobStore.deleteThumbnail(relativePath: thumbnailPath)
            }
            if target.type == ClipType.richText.rawValue,
               let companionTextPath = blobStore.existingBlobPath(hash: target.contentHash, fileExtension: "txt") {
                try? blobStore.deleteBlob(relativePath: companionTextPath)
            }
        }
    }

    // MARK: - 内部写入辅助

    private struct PreparedArtifact {
        let type: ClipType
        let textContent: String?
        let cjkBigramTokens: String
        let previewText: String
        let byteSize: Int
        let charCount: Int?
        let blobPath: String?
        let richFormat: RichTextFormat?
        let thumbnailPath: String?
        let imageWidth: Int?
        let imageHeight: Int?
    }

    /// 预先完成磁盘大对象落盘、缩略图生成、超 1MB 截断、CJK 二元切分与摘要构造（避免在 SQLite 写锁内做耗时操作）
    private func prepareWriteArtifact(for draft: ClipDraft, hash: String) throws -> PreparedArtifact {
        switch draft.payload {
        case .text(let fullText):
            let fullBytes = fullText.utf8.count
            let charCount = fullText.count
            let preview = ContentProcessing.makePreviewText(from: fullText)
            let truncated = ContentProcessing.truncateUTF8(fullText, maxBytes: maxInlineTextBytes)
            let cjkBigrams = CJKTokenizer.bigramDocument(from: truncated.text)

            var blobPath: String?
            if truncated.wasTruncated {
                blobPath = try blobStore.saveBlob(
                    data: Data(fullText.utf8),
                    hash: hash,
                    fileExtension: "txt"
                )
            }

            return PreparedArtifact(
                type: .text,
                textContent: truncated.text,
                cjkBigramTokens: cjkBigrams,
                previewText: preview,
                byteSize: fullBytes,
                charCount: charCount,
                blobPath: blobPath,
                richFormat: nil,
                thumbnailPath: nil,
                imageWidth: nil,
                imageHeight: nil
            )

        case .richText(let plainText, let rawData, let format):
            let charCount = plainText.count
            let preview = ContentProcessing.makePreviewText(from: plainText)
            let truncated = ContentProcessing.truncateUTF8(plainText, maxBytes: maxInlineTextBytes)
            let cjkBigrams = CJKTokenizer.bigramDocument(from: truncated.text)

            // 富文本原始 RTF/HTML 存入 blob
            let richBlobPath = try blobStore.saveBlob(
                data: rawData,
                hash: hash,
                fileExtension: format.fileExtension
            )

            // 若纯文本部分同样超过 1MB，额外部署伴随 .txt 原文供纯文本粘贴读取
            if truncated.wasTruncated {
                _ = try blobStore.saveBlob(
                    data: Data(plainText.utf8),
                    hash: hash,
                    fileExtension: "txt"
                )
            }

            return PreparedArtifact(
                type: .richText,
                textContent: truncated.text,
                cjkBigramTokens: cjkBigrams,
                previewText: preview,
                byteSize: rawData.count,
                charCount: charCount,
                blobPath: richBlobPath,
                richFormat: format,
                thumbnailPath: nil,
                imageWidth: nil,
                imageHeight: nil
            )

        case .image(let pngData, let width, let height):
            let blobPath = try blobStore.saveBlob(data: pngData, hash: hash, fileExtension: "png")
            let thumbnailPath = try blobStore.saveThumbnail(fromImageData: pngData, hash: hash)
            let preview = ContentProcessing.makeImagePreviewText(width: width, height: height)

            return PreparedArtifact(
                type: .image,
                textContent: nil,
                cjkBigramTokens: "",
                previewText: preview,
                byteSize: pngData.count,
                charCount: nil,
                blobPath: blobPath,
                richFormat: nil,
                thumbnailPath: thumbnailPath,
                imageWidth: width,
                imageHeight: height
            )

        case .files(let paths):
            let textContent = ContentProcessing.normalizedFilePathsText(paths)
            let preview = ContentProcessing.makeFilesPreviewText(paths: paths)
            let cjkBigrams = CJKTokenizer.bigramDocument(from: textContent)
            return PreparedArtifact(
                type: .file,
                textContent: textContent,
                cjkBigramTokens: cjkBigrams,
                previewText: preview,
                byteSize: textContent.utf8.count,
                charCount: textContent.count,
                blobPath: nil,
                richFormat: nil,
                thumbnailPath: nil,
                imageWidth: nil,
                imageHeight: nil
            )
        }
    }

    /// 处理 hash 去重命中逻辑：
    /// - 永远不改 created_at、source_bundle_id、source_app_name 与 is_pinned
    /// - 更新 last_used_at（排到普通列表最前）且 use_count + 1
    /// - 若已有记录为纯文本，新记录为富文本，则升级为富文本并补存 RTF/HTML 元数据
    private func handleDuplicate(
        db: Database,
        existing: ClipItem,
        draft: ClipDraft,
        prepared: PreparedArtifact?
    ) throws -> SaveClipResult {
        let shouldUpgradeToRichText = (existing.type == .text && prepared?.type == .richText)

        if shouldUpgradeToRichText, let prepared {
            try db.execute(
                sql: """
                    UPDATE clips
                    SET type = ?,
                        rich_format = ?,
                        blob_path = ?,
                        byte_size = ?,
                        last_used_at = ?,
                        use_count = use_count + 1
                    WHERE id = ?
                    """,
                arguments: [
                    ClipType.richText.rawValue,
                    prepared.richFormat?.rawValue,
                    prepared.blobPath,
                    prepared.byteSize,
                    draft.timestamp,
                    existing.id
                ]
            )
        } else {
            try db.execute(
                sql: """
                    UPDATE clips
                    SET last_used_at = ?,
                        use_count = use_count + 1
                    WHERE id = ?
                    """,
                arguments: [draft.timestamp, existing.id]
            )
        }

        let updated = try ClipItem.fetchOne(
            db,
            sql: "SELECT * FROM clips WHERE id = ?",
            arguments: [existing.id]
        )!
        return SaveClipResult(
            item: updated,
            action: shouldUpgradeToRichText ? .upgradedToRichText : .deduplicated
        )
    }

    private func upsertAppSourceIfNeeded(
        db: Database,
        bundleID: String?,
        appName: String?,
        timestamp: TimeInterval
    ) throws {
        guard let bundleID, !bundleID.isEmpty else { return }
        let resolvedName = (appName?.isEmpty == false) ? appName! : bundleID
        try db.execute(
            sql: """
                INSERT INTO apps (bundle_id, app_name, last_seen_at)
                VALUES (?, ?, ?)
                ON CONFLICT(bundle_id) DO UPDATE SET
                    app_name = excluded.app_name,
                    last_seen_at = excluded.last_seen_at
                """,
            arguments: [bundleID, resolvedName, timestamp]
        )
    }
}
