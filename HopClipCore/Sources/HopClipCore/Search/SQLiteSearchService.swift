// SQLiteSearchService.swift
// 全量搜索服务实现：apps 表子串解析 + 自适应双 FTS 索引（trigram >=3字 + CJK bigram 2字中文）/ 索引倒序早停 + Keyset 分页 + 封顶异步计数

import Foundation
import GRDB

/// 基于 SQLite + FTS5（trigram + CJK bigram）的全量搜索服务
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

            let trigramExpr = QueryParser.buildFTS5MatchExpression(for: query.ftsKeywords)
            let cjkBigramExpr = QueryParser.buildFTS5MatchExpression(for: query.cjkBigramKeywords)

            let probeLimit = self.ftsSelectiveThreshold + 1
            var trigramCount: Int?
            var cjkCount: Int?

            // 2. 在 FTS 倒排索引内零回表探测基数：任意索引命中为 0 直接短路返回空
            if let trigramExpr {
                let count = try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM (SELECT rowid FROM clips_fts WHERE clips_fts MATCH ? LIMIT ?)",
                    arguments: [trigramExpr, probeLimit]
                ) ?? 0
                if count == 0 {
                    return SearchPage(items: [], nextCursor: nil, hasMore: false, query: query)
                }
                trigramCount = count
            }

            if let cjkBigramExpr {
                let count = try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM (SELECT rowid FROM clips_cjk_fts WHERE clips_cjk_fts MATCH ? LIMIT ?)",
                    arguments: [cjkBigramExpr, probeLimit]
                ) ?? 0
                if count == 0 {
                    return SearchPage(items: [], nextCursor: nil, hasMore: false, query: query)
                }
                cjkCount = count
            }

            // 3. 选择基数最小且 <= 阈值的 FTS 索引驱动 JOIN；若均为高频词或无 FTS 词，则走时间索引倒序扫描早停
            let rows: [ClipListItem]
            let trigramSelective = trigramCount.map { $0 <= self.ftsSelectiveThreshold } ?? false
            let cjkSelective = cjkCount.map { $0 <= self.ftsSelectiveThreshold } ?? false

            if cjkSelective && (!trigramSelective || (cjkCount! <= trigramCount!)), let cjkBigramExpr {
                // 由 CJK 二元索引驱动（解决百万条中低频/唯一 2 字中文词扫描瓶颈）
                let remainingLikeKeywords = query.ftsKeywords + query.nonIndexedShortKeywords
                rows = try self.fetchViaFTSJoin(
                    db: db,
                    ftsTableName: "clips_cjk_fts",
                    ftsExpression: cjkBigramExpr,
                    extraLikeKeywords: remainingLikeKeywords,
                    query: query,
                    matchedBundleIDs: matchedBundleIDs,
                    cursor: cursor,
                    fetchLimit: fetchLimit
                )
            } else if trigramSelective, let trigramExpr {
                // 由 trigram 索引驱动
                rows = try self.fetchViaFTSJoin(
                    db: db,
                    ftsTableName: "clips_fts",
                    ftsExpression: trigramExpr,
                    extraLikeKeywords: query.shortKeywords,
                    query: query,
                    matchedBundleIDs: matchedBundleIDs,
                    cursor: cursor,
                    fetchLimit: fetchLimit
                )
            } else {
                // 高频词 / 1 字词 / 仅过滤条件 / 空查询：沿主时间或组合索引倒序扫描 + LIMIT 早停，零临时排序
                rows = try self.fetchViaIndexOrderedScan(
                    db: db,
                    likeKeywords: query.keywords,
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

            let trigramExpr = QueryParser.buildFTS5MatchExpression(for: query.ftsKeywords)
            let cjkBigramExpr = QueryParser.buildFTS5MatchExpression(for: query.cjkBigramKeywords)
            let hasStructuredFilters = matchedBundleIDs != nil
                || query.typeFilter != nil
                || query.pinnedOnly
                || query.timeRange != nil
                || !query.tagFilters.isEmpty

            let rawCount: Int

            if let trigramExpr, cjkBigramExpr == nil, query.nonIndexedShortKeywords.isEmpty, !hasStructuredFilters {
                // 纯 >=3 字符查询：直接扫 clips_fts 倒排索引前 cap+1 条，不回表 clips
                rawCount = try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM (SELECT rowid FROM clips_fts WHERE clips_fts MATCH ? LIMIT ?)",
                    arguments: [trigramExpr, probeLimit]
                ) ?? 0
            } else if let cjkBigramExpr, trigramExpr == nil, query.nonIndexedShortKeywords.isEmpty, !hasStructuredFilters {
                // 纯 2 字中文查询：直接扫 clips_cjk_fts 倒排索引前 cap+1 条，不回表 clips
                rawCount = try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM (SELECT rowid FROM clips_cjk_fts WHERE clips_cjk_fts MATCH ? LIMIT ?)",
                    arguments: [cjkBigramExpr, probeLimit]
                ) ?? 0
            } else if let cjkBigramExpr, trigramExpr == nil {
                rawCount = try self.countViaFTSJoin(
                    db: db,
                    ftsTableName: "clips_cjk_fts",
                    ftsExpression: cjkBigramExpr,
                    extraLikeKeywords: query.nonIndexedShortKeywords,
                    query: query,
                    matchedBundleIDs: matchedBundleIDs,
                    probeLimit: probeLimit
                )
            } else if let trigramExpr {
                rawCount = try self.countViaFTSJoin(
                    db: db,
                    ftsTableName: "clips_fts",
                    ftsExpression: trigramExpr,
                    extraLikeKeywords: query.shortKeywords,
                    query: query,
                    matchedBundleIDs: matchedBundleIDs,
                    probeLimit: probeLimit
                )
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
                    keywords: query.keywords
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

    /// 路径 A：指定 FTS5 虚拟表驱动 JOIN clips（用于命中数 <= 阈值的查询）
    private func fetchViaFTSJoin(
        db: Database,
        ftsTableName: String,
        ftsExpression: String,
        extraLikeKeywords: [String],
        query: SearchQuery,
        matchedBundleIDs: [String]?,
        cursor: KeysetCursor?,
        fetchLimit: Int
    ) throws -> [ClipListItem] {
        var conditions: [String] = ["\(ftsTableName) MATCH ?"]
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
            keywords: extraLikeKeywords
        )
        args.append(fetchLimit)

        let sql = """
            SELECT \(ClipListItem.aliasedSelectColumnSQL("c"))
            FROM \(ftsTableName) f
            JOIN clips c ON c.id = f.rowid
            WHERE \(conditions.joined(separator: " AND "))
            ORDER BY c.is_pinned DESC, c.last_used_at DESC, c.id DESC
            LIMIT ?
            """
        return try ClipListItem.fetchAll(db, sql: sql, arguments: StatementArguments(args))
    }

    private func countViaFTSJoin(
        db: Database,
        ftsTableName: String,
        ftsExpression: String,
        extraLikeKeywords: [String],
        query: SearchQuery,
        matchedBundleIDs: [String]?,
        probeLimit: Int
    ) throws -> Int {
        var conditions: [String] = ["\(ftsTableName) MATCH ?"]
        var args: [any DatabaseValueConvertible] = [ftsExpression]
        appendStructuredFilters(
            to: &conditions,
            arguments: &args,
            query: query,
            matchedBundleIDs: matchedBundleIDs,
            cursor: nil
        )
        appendLikeConditions(
            to: &conditions,
            arguments: &args,
            keywords: extraLikeKeywords
        )
        args.append(probeLimit)

        let sql = """
            SELECT COUNT(*) FROM (
                SELECT 1
                FROM \(ftsTableName) f
                JOIN clips c ON c.id = f.rowid
                WHERE \(conditions.joined(separator: " AND "))
                LIMIT ?
            )
            """
        return try Int.fetchOne(db, sql: sql, arguments: StatementArguments(args)) ?? 0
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
            SELECT \(ClipListItem.aliasedSelectColumnSQL("c"))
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

        if let timeRange = query.timeRange {
            if let start = timeRange.startTimestamp {
                conditions.append("c.last_used_at >= ?")
                args.append(start)
            }
            if let end = timeRange.endTimestamp {
                conditions.append("c.last_used_at < ?")
                args.append(end)
            }
        }

        for tagName in query.tagFilters {
            conditions.append("""
                EXISTS (
                    SELECT 1
                    FROM clip_tags ct
                    JOIN tags t ON t.id = ct.tag_id
                    WHERE ct.clip_id = c.id AND LOWER(t.name) = LOWER(?)
                )
                """)
            args.append(tagName)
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
            let pattern = QueryParser.makeEscapedLikePattern(for: keyword)
            conditions.append("(c.title LIKE ? ESCAPE '\\' OR c.text_content LIKE ? ESCAPE '\\' OR c.ocr_text LIKE ? ESCAPE '\\')")
            args.append(pattern)
            args.append(pattern)
            args.append(pattern)
        }
    }
}
