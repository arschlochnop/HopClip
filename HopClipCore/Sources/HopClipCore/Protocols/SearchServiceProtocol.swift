// SearchServiceProtocol.swift
// SearchService 抽象协议，便于 UI 层解耦与单元测试

import Foundation

/// 全量搜索服务协议（支持多关键词 AND、过滤语法、FTS5 trigram + LIKE 回退、Keyset 分页与异步封顶计数）
public protocol SearchServiceProtocol: Sendable {
    /// 解析原始搜索字符串为结构化查询
    func parseQuery(_ rawText: String) -> SearchQuery

    /// 按结构化查询分页拉取结果（排序统一为：is_pinned DESC, last_used_at DESC, id DESC）
    func search(
        query: SearchQuery,
        limit: Int,
        after cursor: KeysetCursor?
    ) async throws -> SearchPage

    /// 异步统计查询命中总数（最多统计到 cap + 1 即停止，超过 cap 返回 .capped(cap)）
    func count(query: SearchQuery, cap: Int) async throws -> SearchCount
}

public extension SearchServiceProtocol {
    func search(
        rawText: String,
        limit: Int = 50,
        after cursor: KeysetCursor? = nil
    ) async throws -> SearchPage {
        let parsed = parseQuery(rawText)
        return try await search(query: parsed, limit: limit, after: cursor)
    }

    func count(query: SearchQuery) async throws -> SearchCount {
        try await count(query: query, cap: 10_000)
    }
}
