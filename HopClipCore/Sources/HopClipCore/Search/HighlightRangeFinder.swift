// HighlightRangeFinder.swift
// 计算搜索关键词在展示文本中的全部命中区间（大小写不敏感、自动合并重叠区间，供 UI 高亮渲染）

import Foundation

/// 关键词命中区间查找工具
public enum HighlightRangeFinder {
    /// 查找所有关键词在文本中的命中区间（返回按起始位置升序且互不重叠的 Range 数组）
    public static func findRanges(in text: String, keywords: [String]) -> [Range<String.Index>] {
        guard !text.isEmpty, !keywords.isEmpty else { return [] }

        var rawRanges: [Range<String.Index>] = []
        for keyword in keywords where !keyword.isEmpty {
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let found = text.range(
                    of: keyword,
                    options: [.caseInsensitive],
                    range: searchStart..<text.endIndex
                  ) {
                if !found.isEmpty {
                    rawRanges.append(found)
                }
                // 向前推进至少一个字符（允许发现重叠的后续匹配，同时避免零宽死循环）
                searchStart = found.lowerBound < found.upperBound
                    ? found.upperBound
                    : text.index(after: searchStart)
            }
        }

        guard !rawRanges.isEmpty else { return [] }

        // 按起始位置升序排序并合并重叠/相邻区间
        rawRanges.sort { lhs, rhs in
            if lhs.lowerBound != rhs.lowerBound {
                return lhs.lowerBound < rhs.lowerBound
            }
            return lhs.upperBound < rhs.upperBound
        }

        var merged: [Range<String.Index>] = []
        merged.reserveCapacity(rawRanges.count)

        for range in rawRanges {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                let newUpper = max(last.upperBound, range.upperBound)
                merged[merged.count - 1] = last.lowerBound..<newUpper
            } else {
                merged.append(range)
            }
        }
        return merged
    }
}
