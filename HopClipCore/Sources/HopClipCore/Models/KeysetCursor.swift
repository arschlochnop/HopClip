// KeysetCursor.swift
// 基于 (is_pinned DESC, last_used_at DESC, id DESC) 的 Keyset 分页游标与分页结果

import Foundation
import GRDB

/// Keyset 分页游标，对应主索引 (is_pinned DESC, last_used_at DESC, id DESC)
public struct KeysetCursor: Equatable, Hashable, Sendable {
    public let isPinned: Bool
    public let lastUsedAt: TimeInterval
    public let id: Int64

    public init(isPinned: Bool, lastUsedAt: TimeInterval, id: Int64) {
        self.isPinned = isPinned
        self.lastUsedAt = lastUsedAt
        self.id = id
    }
}

/// 一页轻量列表记录
public struct ClipPage: Equatable, Sendable {
    public let items: [ClipListItem]
    public let nextCursor: KeysetCursor?
    public let hasMore: Bool

    public init(items: [ClipListItem], nextCursor: KeysetCursor?, hasMore: Bool) {
        self.items = items
        self.nextCursor = nextCursor
        self.hasMore = hasMore
    }
}

/// apps 表模型：缓存去重后的来源应用信息，用于加速 app: 子串过滤
public struct AppSource: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "apps"

    public var bundleID: String
    public var appName: String
    public var lastSeenAt: TimeInterval

    public init(bundleID: String, appName: String, lastSeenAt: TimeInterval) {
        self.bundleID = bundleID
        self.appName = appName
        self.lastSeenAt = lastSeenAt
    }

    enum CodingKeys: String, CodingKey {
        case bundleID = "bundle_id"
        case appName = "app_name"
        case lastSeenAt = "last_seen_at"
    }
}
