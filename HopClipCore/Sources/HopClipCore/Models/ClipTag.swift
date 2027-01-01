// ClipTag.swift
// 分组/标签领域模型与就地编辑返回结果（v0.3.0）

import Foundation
import GRDB

/// 自定义标签模型（映射 tags 表）
public struct ClipTag: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: Int64
    public var name: String
    public var colorHex: String
    public var icon: String?
    public var sortOrder: Int
    public var createdAt: TimeInterval

    /// 预设的 6 组柔和系统色（用于标签圆点与新建默认色）
    public static let presetColors: [String] = [
        "#38BDF8", // 天空蓝
        "#34D399", // 翡翠绿
        "#FBBF24", // 暖琥珀
        "#F472B6", // 玫瑰粉
        "#A78BFA", // 薰衣草紫
        "#FB7185"  // 珊瑚红
    ]

    public init(
        id: Int64,
        name: String,
        colorHex: String = "#38BDF8",
        icon: String? = nil,
        sortOrder: Int = 0,
        createdAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.icon = icon
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case colorHex = "color"
        case icon
        case sortOrder = "sort_order"
        case createdAt = "created_at"
    }
}

extension ClipTag: FetchableRecord, TableRecord {
    public static let databaseTableName = "tags"
}

/// 就地编辑文本内容的执行结果
public enum InlineEditResult: Equatable, Sendable {
    /// 成功更新原条目并同步 FTS5 / CJK 二元索引
    case updated(ClipItem)
    /// 编辑后的内容与历史中另一条记录的 content_hash 完全一致（未覆盖原条目，返回冲突条目供提示或跳转）
    case duplicateConflict(existingItem: ClipItem)
    /// 目标条目不存在或不支持文本就地编辑
    case notFound
}
