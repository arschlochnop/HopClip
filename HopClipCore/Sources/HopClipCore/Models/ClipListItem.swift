// ClipListItem.swift
// 左侧历史列表使用的轻量投影模型（不读取 text_content，严格控制常驻内存）

import Foundation
import GRDB

/// 列表页轻量条目模型，仅包含单行渲染与 Keyset 分页所需字段
public struct ClipListItem: Codable, Equatable, Sendable, Identifiable, FetchableRecord {
    public var id: Int64
    public var type: ClipType
    public var previewText: String
    public var sourceBundleID: String?
    public var sourceAppName: String?
    public var lastUsedAt: TimeInterval
    public var isPinned: Bool
    public var thumbnailPath: String?
    public var imageWidth: Int?
    public var imageHeight: Int?

    public init(
        id: Int64,
        type: ClipType,
        previewText: String,
        sourceBundleID: String?,
        sourceAppName: String?,
        lastUsedAt: TimeInterval,
        isPinned: Bool,
        thumbnailPath: String?,
        imageWidth: Int?,
        imageHeight: Int?
    ) {
        self.id = id
        self.type = type
        self.previewText = previewText
        self.sourceBundleID = sourceBundleID
        self.sourceAppName = sourceAppName
        self.lastUsedAt = lastUsedAt
        self.isPinned = isPinned
        self.thumbnailPath = thumbnailPath
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
    }

    /// 供 Keyset 分页使用的游标
    public var keysetCursor: KeysetCursor {
        KeysetCursor(isPinned: isPinned, lastUsedAt: lastUsedAt, id: id)
    }

    enum CodingKeys: String, CodingKey {
        case id
        case type
        case previewText = "preview_text"
        case sourceBundleID = "source_bundle_id"
        case sourceAppName = "source_app_name"
        case lastUsedAt = "last_used_at"
        case isPinned = "is_pinned"
        case thumbnailPath = "thumbnail_path"
        case imageWidth = "image_width"
        case imageHeight = "image_height"
    }

    /// 列表查询的标准列清单（不包含大块 text_content）
    public static let selectColumnSQL = """
        id, type, preview_text, source_bundle_id, source_app_name, \
        last_used_at, is_pinned, thumbnail_path, image_width, image_height
        """
}
