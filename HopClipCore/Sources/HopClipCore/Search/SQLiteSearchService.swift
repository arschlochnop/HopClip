// SQLiteSearchService.swift
// 全量搜索服务实现：apps 表子串解析 + 自适应 FTS5 trigram / 索引倒序早停 + 1~2 字 LIKE 回退 + Keyset 分页 + 封顶异步计数

import Foundation
import GRDB

/// 基于 SQLite + FTS5 trigram 的全量搜索服务
public final class SQLiteSearchService: SearchServiceProtocol, Sendable {
    /// FTS5 选择性阈值：命中行数 <= 阈值走 FTS5 JOIN；超过阈值切换为按时间索引倒序扫描早停，避免几十万行全量排序
    public static let defaultFTSSelectiveThreshold: Int = 5_000

    private let databaseManager: DatabaseManager
    private let ftsSelectiveThreshold: Int

    public init(
        databaseManager: DatabaseManager,
        ftsSelectiveThreshold: Int = SQLiteSearchService.defaultFTSSelectiveThreshold
    ) {
        self.databaseManager = databaseManager
        self.ftsSelectiveThreshold = max(1, ftsSelectiveThreshold)
    }

    public func parseQuery(_ rawText: String) -> SearchQuery {
        QueryParser.parse(rawText)
    }

    // MARK: - 分页搜索

    public func search(
        query: SearchQuery,
        limit: Int = 50,
        after cursor: KeysetCursor? = nil
    ) async throws -> SearchPage {
        let safeLimit = max(1, limit)
        let fetchLimit = safeLimit + 1

        return try await databaseManager.dbPool.read { db in
            // 1. 若含 app: 过滤，先从体积很小的 apps 表解析出命中的 bundle_id 列表
            let matchedBundleIDs = try self.resolveMatchedBundleIDs(db: db, appFilters: query.appFilters)
            if let matchedBundleIDs, matchedBundleIDs.isEmpty {
                return SearchPage(items: [], nextCursor: nil, hasMore: false, query: query)
            }

            let rows: [ClipListItem]
            let ftsKeywords = query.ftsKeywords

            if let ftsExpression = QueryParser.buildFTS5MatchExpression(for: ftsKeywords) {
                // 2. 仅在 FTS5 倒排索引内探测命中基数（不回表 clips）
                let probeLimit = self.ftsSelectiveThreshold + 1
                let probedCount = try Int.fetchOne(
                    db,
                    sql: """
                        SELECT COUNT(*) FROM (
                            SELECT rowid FROM clips_fts WHERE clips_fts MATCH ? LIMIT ?
                        )
                        """,
                    arguments: [ftsExpression, probeLimit]
                ) ?? 0

                if probedCount == 0 {
                    return SearchPage(items: [], nextCursor: nil, hasMore: false, query: query)
                }

                if probedCount <= self.ftsSelectiveThreshold {
                    // 2a. 选择性较高：走 FTS5 JOIN clips + 精确时间排序（至多排序 <= threshold 行）
                    rows = try self.fetchViaFTSJoin(
                        db: db,
                        ftsExpression: ftsExpression,
                        shortKeywords: query.shortKeywords,
                        query: query,
                        matchedBundleIDs: matchedBundleIDs,
                        cursor: cursor,
                        fetchLimit: fetchLimit
                    )
                } else {
                    // 2b. 高频词（> threshold 行）：翻转驱动方向，沿时间索引倒序扫描 + LIKE 早停，避免几十万行全量排序
                    rows = try self.fetchViaIndexOrderedScan(
                        db: db,
                        likeKeywords: query.keywords,
                        query: query,
                        matchedBundleIDs: matchedBundleIDs,
                        cursor: cursor,
                        fetchLimit: fetchLimit
                    )
                }
            } else {
                // 3. 无搜索词 / 仅过滤语法 / 仅 1~2 字符短词：沿时间索引倒序扫描 + LIMIT 早停
                //    （架构上保留阶段 7 按需引入 CJK 二元切分 FTS 列的演进空间）
                rows = try self.fetchViaIndexOrderedScan(
                    db: db,
                    likeKeywords: query.shortKeywords,
                    query: query,
                    matchedBundleIDs: matchedBundleIDs,
                    cursor: cursor,
                    fetchLimit: fetchLimit
                )
            }

            let hasMore = rows.count > safeLimit
            let pageItems = hasMore ? Array(rows.prefix(safeLimit)) : rows
            let nextCursor = hasMore ? pageItems.last?.keysetCursor : nil
            return SearchPage(
                items: pageItems,
                nextCursor: nextCursor,
                hasMore: hasMore,
                query: query
            )
        }
    }

    // MARK: - 异步封顶计数（超过 cap 返回 .capped(cap)）

    public func count(query: SearchQuery, cap: Int = 10_000) async throws -> SearchCount {
        let safeCap = max(1, cap)
        let probeLimit = safeCap + 1

        return try await databaseManager.dbPool.read { db in
            let matchedBundleIDs = try self.resolveMatchedBundleIDs(db: db, appFilters: query.appFilters)
            if let matchedBundleIDs, matchedBundleIDs.isEmpty {
                return .exact(0)
            }

            let ftsExpression = QueryParser.buildFTS5MatchExpression(for: query.ftsKeywords)
            let rawCount: Int

            if let ftsExpression,
               query.shortKeywords.isEmpty,
               matchedBundleIDs == nil,
               query.typeFilter == nil,
               !query.pinnedOnly {
                // 纯 FTS5 关键词查询：仅扫描 FTS5 索引前 cap+1 条，无需回表 clips
                rawCount = try Int.fetchOne(
                    db,
                    sql: """
                        SELECT COUNT(*) FROM (
                            SELECT rowid FROM clips_fts WHERE clips_fts MATCH ? LIMIT ?
                        )
                        """,
                    arguments: [ftsExpression, probeLimit]
                ) ?? 0
            } else if let ftsExpression {
                var conditions: [String] = ["clips_fts MATCH ?"]
                var args: [any DatabaseValueConvertible] = [ftsExpression]
                self.appendStructuredFilters(
                    to: &conditions,
                    arguments: &args,
                    query: query,
                    matchedBundleIDs: matchedBundleIDs,
                    cursor: nil
                )
                self.appendLikeConditions(
                    to: &conditions,
                    arguments: &args,
                    keywords: query.shortKeywords
                )
                args.append(probeLimit)

                let sql = """
                    SELECT COUNT(*) FROM (
                        SELECT 1
                        FROM clips_fts f
                        JOIN clips c ON c.id = f.rowid
                        WHERE \(conditions.joined(separator: " AND "))
                        LIMIT ?
                    )
                    """
                rawCount = try Int.fetchOne(db, sql: sql, arguments: StatementArguments(args)) ?? 0
            } else {
                var conditions: [String] = []
                var args: [any DatabaseValueConvertible] = []
                self.appendStructuredFilters(
                    to: &conditions,
                    arguments: &args,
                    query: query,
                    matchedBundleIDs: matchedBundleIDs,
                    cursor: nil
                )
                self.appendLikeConditions(
                    to: &conditions,
                    arguments: &args,
                    keywords: query.shortKeywords
                )
                args.append(probeLimit)

                let whereClause = conditions.isEmpty ? "" : "WHERE \(conditions.joined(separator: " AND "))"
                let sql = """
                    SELECT COUNT(*) FROM (
                        SELECT 1
                        FROM clips c
                        \(whereClause)
                        LIMIT ?
                    )
                    """
                rawCount = try Int.fetchOne(db, sql: sql, arguments: StatementArguments(args)) ?? 0
            }

            if rawCount > safeCap {
                return .capped(safeCap)
            }
            return .exact(rawCount)
        }
    }

    // MARK: - 私有查询构造

    /// 从 apps 表按大小写不敏感子串匹配来源应用，返回去重 bundle_id 列表（nil 表示未指定 app: 过滤）
    private func resolveMatchedBundleIDs(
        db: Database,
        appFilters: [String]
    ) throws -> [String]? {
        guard !appFilters.isEmpty else { return nil }

        var conditions: [String] = []
        var args: [any DatabaseValueConvertible] = []
        for filter in appFilters {
            let pattern = QueryParser.makeEscapedLikePattern(for: filter)
            conditions.append("(app_name LIKE ? ESCAPE '\\' OR bundle_id LIKE ? ESCAPE '\\')")
            args.append(pattern)
            args.append(pattern)
        }

        let sql = "SELECT bundle_id FROM apps WHERE \(conditions.joined(separator: " AND "))"
        return try String.fetchAll(db, sql: sql, arguments: StatementArguments(args))
    }

    /// 路径 A：FTS5 驱动 JOIN clips（用于命中数 <= 阈值的查询）
    private func fetchViaFTSJoin(
        db: Database,
        ftsExpression: String,
        shortKeywords: [String],
        query: SearchQuery,
        matchedBundleIDs: [String]?,
        cursor: KeysetCursor?,
        fetchLimit: Int
    ) throws -> [ClipListItem] {
        var conditions: [String] = ["clips_fts MATCH ?"]
        var args: [any DatabaseValueConvertible] = [ftsExpression]

        appendStructuredFilters(
            to: &conditions,
            arguments: &args,
            query: query,
            matchedBundleIDs: matchedBundleIDs,
            cursor: cursor
        )
        appendLikeConditions(
            to: &conditions,
            arguments: &args,
            keywords: shortKeywords
        )
        args.append(fetchLimit)

        let sql = """
            SELECT c.id, c.type, c.preview_text, c.source_bundle_id, c.source_app_name,
                   c.last_used_at, c.is_pinned, c.thumbnail_path, c.image_width, c.image_height
            FROM clips_fts f
            JOIN clips c ON c.id = f.rowid
            WHERE \(conditions.joined(separator: " AND "))
            ORDER BY c.is_pinned DESC, c.last_used_at DESC, c.id DESC
            LIMIT ?
            """
        return try ClipListItem.fetchAll(db, sql: sql, arguments: StatementArguments(args))
    }

    /// 路径 B：按主时间索引（或 type/source_bundle 组合索引）倒序扫描 + LIKE 早停（无临时排序）
    private func fetchViaIndexOrderedScan(
        db: Database,
        likeKeywords: [String],
        query: SearchQuery,
        matchedBundleIDs: [String]?,
        cursor: KeysetCursor?,
        fetchLimit: Int
    ) throws -> [ClipListItem] {
        var conditions: [String] = []
        var args: [any DatabaseValueConvertible] = []

        appendStructuredFilters(
            to: &conditions,
            arguments: &args,
            query: query,
            matchedBundleIDs: matchedBundleIDs,
            cursor: cursor
        )
        appendLikeConditions(
            to: &conditions,
            arguments: &args,
            keywords: likeKeywords
        )
        args.append(fetchLimit)

        let whereClause = conditions.isEmpty ? "" : "WHERE \(conditions.joined(separator: " AND "))"
        let sql = """
            SELECT c.id, c.type, c.preview_text, c.source_bundle_id, c.source_app_name,
                   c.last_used_at, c.is_pinned, c.thumbnail_path, c.image_width, c.image_height
            FROM clips c
            \(whereClause)
            ORDER BY c.is_pinned DESC, c.last_used_at DESC, c.id DESC
            LIMIT ?
            """
        return try ClipListItem.fetchAll(db, sql: sql, arguments: StatementArguments(args))
    }

    private func appendStructuredFilters(
        to conditions: inout [String],
        arguments args: inout [any DatabaseValueConvertible],
        query: SearchQuery,
        matchedBundleIDs: [String]?,
        cursor: KeysetCursor?
    ) {
        if query.pinnedOnly {
            conditions.append("c.is_pinned = 1")
        }

        if let typeFilter = query.typeFilter {
            let dbTypes = typeFilter.databaseClipTypes
            if dbTypes.count == 1 {
                conditions.append("c.type = ?")
                args.append(dbTypes[0].rawValue)
            } else {
                let placeholders = Array(repeating: "?", count: dbTypes.count).joined(separator: ", ")
                conditions.append("c.type IN (\(placeholders))")
                for clipType in dbTypes {
                    args.append(clipType.rawValue)
                }
            }
        }

        if let matchedBundleIDs {
            if matchedBundleIDs.count == 1 {
                conditions.append("c.source_bundle_id = ?")
                args.append(matchedBundleIDs[0])
            } else {
                let placeholders = Array(repeating: "?", count: matchedBundleIDs.count).joined(separator: ", ")
                conditions.append("c.source_bundle_id IN (\(placeholders))")
                for bundleID in matchedBundleIDs {
                    args.append(bundleID)
                }
            }
        }

        if let cursor {
            conditions.append("(c.is_pinned, c.last_used_at, c.id) < (?, ?, ?)")
            args.append(cursor.isPinned ? 1 : 0)
            args.append(cursor.lastUsedAt)
            args.append(cursor.id)
        }
    }

    private func appendLikeConditions(
        to conditions: inout [String],
        arguments args: inout [any DatabaseValueConvertible],
        keywords: [String]
    ) {
        for keyword in keywords {
            conditions.append("c.text_content LIKE ? ESCAPE '\\'")
            args.append(QueryParser.makeEscapedLikePattern(for: keyword))
        }
    }
}
