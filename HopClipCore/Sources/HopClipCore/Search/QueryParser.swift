// QueryParser.swift
// 查询语法解析器：空格分隔多关键词 AND、app:/type:/pinned: 过滤语法，以及 FTS5 / LIKE 转义工具

import Foundation

/// 解析用户输入查询字符串为结构化 SearchQuery
public enum QueryParser {
    /// 解析原始搜索文本
    /// 支持语法：
    /// - 空格（含全角空格）分隔多个关键词，AND 关系
    /// - `app:chrome`：来源应用名 / bundle id 大小写不敏感子串过滤
    /// - `type:text|rich|image|file`：内容类型过滤（未识别的 `type:xxx` 如 `type:string` 回退为普通关键词）
    /// - `pinned:` 或 `pinned:true`：仅置顶过滤
    /// - `time:today|yesterday|7d|30d|<N>d`、`after:YYYY-MM-DD`、`before:YYYY-MM-DD`：时间范围过滤
    public static func parse(
        _ rawText: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> SearchQuery {
        let tokens = rawText
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)

        var keywords: [String] = []
        var seenKeywords = Set<String>()
        var appFilters: [String] = []
        var seenApps = Set<String>()
        var tagFilters: [String] = []
        var seenTags = Set<String>()
        var typeFilter: ClipTypeFilter?
        var pinnedOnly = false
        var startTimestamp: TimeInterval?
        var endTimestamp: TimeInterval?

        for token in tokens {
            let lower = token.lowercased()

            // 1. pinned: / pinned:true / pinned:false
            if lower == "pinned:" || lower == "pinned:true" || lower == "pinned:1" || lower == "pinned:yes" {
                pinnedOnly = true
                continue
            }
            if lower == "pinned:false" || lower == "pinned:0" || lower == "pinned:no" {
                pinnedOnly = false
                continue
            }

            // 2. app:<子串>
            if lower.hasPrefix("app:") {
                let value = String(token.dropFirst(4))
                if !value.isEmpty {
                    let normalized = value.lowercased()
                    if seenApps.insert(normalized).inserted {
                        appFilters.append(value)
                    }
                }
                // 输入过程中的半截 "app:" 忽略，不当作正文关键词
                continue
            }

            // 3. type:<类型>
            if lower.hasPrefix("type:") {
                let value = String(lower.dropFirst(5))
                if value.isEmpty {
                    // 输入过程中的半截 "type:" 忽略
                    continue
                }
                if let parsedType = parseTypeFilter(value) {
                    typeFilter = parsedType
                    continue
                }
                // 未识别的值（如搜代码里的 "type:string"）回退当作普通关键词检索
            }

            // 4. time:<today|yesterday|7d|30d|Nd>
            if lower.hasPrefix("time:") {
                let value = String(lower.dropFirst(5))
                if value.isEmpty {
                    continue
                }
                if let range = parseTimeToken(value, now: now, calendar: calendar) {
                    if let s = range.startTimestamp {
                        startTimestamp = max(startTimestamp ?? s, s)
                    }
                    if let e = range.endTimestamp {
                        endTimestamp = min(endTimestamp ?? e, e)
                    }
                    continue
                }
            }

            // 5. after:YYYY-MM-DD（含当日 00:00:00 起）
            if lower.hasPrefix("after:") {
                let value = String(lower.dropFirst(6))
                if value.isEmpty {
                    continue
                }
                if let date = parseISODate(value, calendar: calendar) {
                    let ts = date.timeIntervalSince1970
                    startTimestamp = max(startTimestamp ?? ts, ts)
                    continue
                }
            }

            // 6. before:YYYY-MM-DD（含当日，等价于次日 00:00:00 之前）
            if lower.hasPrefix("before:") {
                let value = String(lower.dropFirst(7))
                if value.isEmpty {
                    continue
                }
                if let date = parseISODate(value, calendar: calendar),
                   let nextDay = calendar.date(byAdding: .day, value: 1, to: date) {
                    let ts = nextDay.timeIntervalSince1970
                    endTimestamp = min(endTimestamp ?? ts, ts)
                    continue
                }
            }

            // 7. tag:<标签名> 或 #<标签名>（半截 "tag:" / "#" 忽略）
            if lower.hasPrefix("tag:") {
                let value = String(token.dropFirst(4))
                if !value.isEmpty {
                    let normalized = value.lowercased()
                    if seenTags.insert(normalized).inserted {
                        tagFilters.append(value)
                    }
                }
                continue
            }
            if token.hasPrefix("#") && !token.hasPrefix("##") {
                let value = String(token.dropFirst(1))
                // 过滤颜色十六进制（如 #3B82F6 / #fff）或纯数字，避免误把色值当标签过滤
                let isHexColor = (value.count == 3 || value.count == 6 || value.count == 8)
                    && value.allSatisfy { $0.isHexDigit }
                if value.isEmpty {
                    continue
                }
                if !isHexColor {
                    let normalized = value.lowercased()
                    if seenTags.insert(normalized).inserted {
                        tagFilters.append(value)
                    }
                    continue
                }
            }

            // 8. 普通正文关键词（按小写去重保序）
            if seenKeywords.insert(lower).inserted {
                keywords.append(token)
            }
        }

        let timeRange: TimeRangeFilter? = (startTimestamp != nil || endTimestamp != nil)
            ? TimeRangeFilter(startTimestamp: startTimestamp, endTimestamp: endTimestamp)
            : nil

        return SearchQuery(
            rawText: rawText,
            keywords: keywords,
            appFilters: appFilters,
            typeFilter: typeFilter,
            pinnedOnly: pinnedOnly,
            timeRange: timeRange,
            tagFilters: tagFilters
        )
    }

    /// 将多个 >=3 字符关键词拼接为安全的 FTS5 trigram AND 查询表达式
    public static func buildFTS5MatchExpression(for ftsKeywords: [String]) -> String? {
        guard !ftsKeywords.isEmpty else { return nil }
        return ftsKeywords
            .map { ContentProcessing.escapeFTS5Term($0) }
            .joined(separator: " AND ")
    }

    /// 对 SQLite LIKE 模式中的通配符（\、%、_）做转义，配合 `ESCAPE '\'` 使用
    public static func makeEscapedLikePattern(for keyword: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(keyword.count + 4)
        escaped.append("%")
        for ch in keyword {
            if ch == "\\" || ch == "%" || ch == "_" {
                escaped.append("\\")
            }
            escaped.append(ch)
        }
        escaped.append("%")
        return escaped
    }

    // MARK: - 私有辅助

    private static func parseTypeFilter(_ value: String) -> ClipTypeFilter? {
        switch value {
        case "text", "txt":
            return .text
        case "rich", "richtext", "rich_text":
            return .rich
        case "image", "img":
            return .image
        case "file", "files":
            return .file
        default:
            return nil
        }
    }

    private static func parseTimeToken(
        _ value: String,
        now: Date,
        calendar: Calendar
    ) -> TimeRangeFilter? {
        switch value {
        case "today", "今天":
            return TimeRangePreset.today.resolvedRange(now: now, calendar: calendar)
        case "yesterday", "昨天":
            return TimeRangePreset.yesterday.resolvedRange(now: now, calendar: calendar)
        case "week", "7d", "7天":
            return TimeRangePreset.last7Days.resolvedRange(now: now, calendar: calendar)
        case "month", "30d", "30天":
            return TimeRangePreset.last30Days.resolvedRange(now: now, calendar: calendar)
        default:
            if value.hasSuffix("d"), let days = Int(value.dropLast()), days > 0, days <= 3650 {
                let start = calendar.date(byAdding: .day, value: -days, to: now)
                    ?? now.addingTimeInterval(-Double(days) * 86_400)
                return TimeRangeFilter(startTimestamp: start.timeIntervalSince1970, endTimestamp: nil)
            }
            return nil
        }
    }

    private static func parseISODate(_ value: String, calendar: Calendar) -> Date? {
        let parts = value.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return nil
        }
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        return calendar.date(from: comps)
    }
}
