// SearchQuery.swift
// 结构化搜索查询模型与分页/计数返回类型（SPEC 3.4）

import Foundation

/// type: 过滤条件枚举
public enum ClipTypeFilter: String, Equatable, Hashable, Sendable, CaseIterable {
    /// type:text 同时命中纯文本与富文本
    case text
    /// type:rich 只查富文本
    case rich
    /// type:image 查图片
    case image
    /// type:file 查文件引用
    case file

    /// 对应的 clips.type 数据库枚举值集合
    public var databaseClipTypes: [ClipType] {
        switch self {
        case .text: return [.text, .richText]
        case .rich: return [.richText]
        case .image: return [.image]
        case .file: return [.file]
        }
    }
}

/// 时间范围过滤条件（作用于 clips.last_used_at，闭开区间 [startTimestamp, endTimestamp)）
public struct TimeRangeFilter: Equatable, Hashable, Sendable {
    public let startTimestamp: TimeInterval?
    public let endTimestamp: TimeInterval?

    public init(startTimestamp: TimeInterval? = nil, endTimestamp: TimeInterval? = nil) {
        self.startTimestamp = startTimestamp
        self.endTimestamp = endTimestamp
    }

    public var isEmpty: Bool {
        startTimestamp == nil && endTimestamp == nil
    }
}

/// 预设时间范围（供界面筛选下拉与 time: 语法共用）
public enum TimeRangePreset: String, Equatable, Hashable, Sendable, CaseIterable, Identifiable {
    case today
    case yesterday
    case last7Days = "7d"
    case last30Days = "30d"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .today: return "今天"
        case .yesterday: return "昨天"
        case .last7Days: return "近 7 天"
        case .last30Days: return "近 30 天"
        }
    }

    public func resolvedRange(now: Date = Date(), calendar: Calendar = .current) -> TimeRangeFilter {
        let startOfToday = calendar.startOfDay(for: now)
        switch self {
        case .today:
            return TimeRangeFilter(startTimestamp: startOfToday.timeIntervalSince1970, endTimestamp: nil)
        case .yesterday:
            let startOfYesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday)
                ?? startOfToday.addingTimeInterval(-86_400)
            return TimeRangeFilter(
                startTimestamp: startOfYesterday.timeIntervalSince1970,
                endTimestamp: startOfToday.timeIntervalSince1970
            )
        case .last7Days:
            let start = calendar.date(byAdding: .day, value: -7, to: now)
                ?? now.addingTimeInterval(-7 * 86_400)
            return TimeRangeFilter(startTimestamp: start.timeIntervalSince1970, endTimestamp: nil)
        case .last30Days:
            let start = calendar.date(byAdding: .day, value: -30, to: now)
                ?? now.addingTimeInterval(-30 * 86_400)
            return TimeRangeFilter(startTimestamp: start.timeIntervalSince1970, endTimestamp: nil)
        }
    }
}

/// 经 QueryParser 解析后的结构化查询条件
public struct SearchQuery: Equatable, Hashable, Sendable {
    /// 原始输入文本
    public let rawText: String
    /// 空格分隔后的正文关键词（AND 关系，已去重保序）
    public let keywords: [String]
    /// app: 来源应用子串过滤（大小写不敏感，多条为 AND 关系）
    public let appFilters: [String]
    /// type: 内容类型过滤
    public let typeFilter: ClipTypeFilter?
    /// pinned: / pinned:true 仅置顶过滤
    public let pinnedOnly: Bool
    /// time: / after: / before: 时间范围过滤（v0.2 新增）
    public let timeRange: TimeRangeFilter?
    /// tag: / # 自定义标签过滤（大小写不敏感，多标签为 AND 关系，v0.3 新增）
    public let tagFilters: [String]

    public init(
        rawText: String,
        keywords: [String] = [],
        appFilters: [String] = [],
        typeFilter: ClipTypeFilter? = nil,
        pinnedOnly: Bool = false,
        timeRange: TimeRangeFilter? = nil,
        tagFilters: [String] = []
    ) {
        self.rawText = rawText
        self.keywords = keywords
        self.appFilters = appFilters
        self.typeFilter = typeFilter
        self.pinnedOnly = pinnedOnly
        self.timeRange = (timeRange?.isEmpty == true) ? nil : timeRange
        self.tagFilters = tagFilters
    }

    /// 是否没有任何关键词与过滤条件（等价于浏览全部历史）
    public var isEmpty: Bool {
        keywords.isEmpty
            && appFilters.isEmpty
            && typeFilter == nil
            && !pinnedOnly
            && timeRange == nil
            && tagFilters.isEmpty
    }

    /// 长度 >= 3 字符的关键词（可走 FTS5 trigram 索引）
    public var ftsKeywords: [String] {
        keywords.filter { $0.count >= 3 }
    }

    /// 2 字符纯中文（CJK）关键词（可走 v2 clips_cjk_fts 二元切分倒排索引）
    public var cjkBigramKeywords: [String] {
        keywords.filter { CJKTokenizer.isTwoCharCJK($0) }
    }

    /// 长度 1~2 字符的短关键词（含 2 字中文与 1 字词/短英文）
    public var shortKeywords: [String] {
        keywords.filter { $0.count < 3 }
    }

    /// 无法走任何 FTS 索引的短关键词（1 字符词或 2 字符非纯 CJK 词），回退 LIKE 倒序早停
    public var nonIndexedShortKeywords: [String] {
        keywords.filter { $0.count < 3 && !CJKTokenizer.isTwoCharCJK($0) }
    }
}

/// 异步统计的命中总数（超过阈值返回 capped，避免百万级全量 COUNT 拖慢响应）
public enum SearchCount: Equatable, Sendable {
    case exact(Int)
    case capped(Int)

    /// 供 UI 搜索栏右侧展示的格式化文案（超过 10,000 显示 "10,000+"）
    public var displayText: String {
        switch self {
        case .exact(let value):
            return "\(value.formatted()) 条"
        case .capped(let cap):
            return "\(cap.formatted())+"
        }
    }
}

/// 一页搜索结果（复用 KeysetCursor 实现全模式无偏移退化分页）
public struct SearchPage: Equatable, Sendable {
    public let items: [ClipListItem]
    public let nextCursor: KeysetCursor?
    public let hasMore: Bool
    public let query: SearchQuery

    public init(
        items: [ClipListItem],
        nextCursor: KeysetCursor?,
        hasMore: Bool,
        query: SearchQuery
    ) {
        self.items = items
        self.nextCursor = nextCursor
        self.hasMore = hasMore
        self.query = query
    }
}
