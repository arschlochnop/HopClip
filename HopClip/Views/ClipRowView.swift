// ClipRowView.swift
// 左侧列表单行视图（SPEC 4.4）：行高 40pt，应用图标 20pt + 首行摘要 13pt + 置顶图钉 + 前 9 条 ⌘1~⌘9，不显示相对时间

import AppKit
import HopClipCore
import SwiftUI

/// 历史列表单行条目视图（遵守 Equatable，选中切换时仅重绘发生变化的 2 行而非整页 50 行）
struct ClipRowView: View, Equatable {
    let item: ClipListItem
    let rowIndex: Int
    let isSelected: Bool
    let highlightKeywords: [String]
    let thumbnailCache: ThumbnailImageCache

    @State private var thumbnailImage: NSImage?

    static func == (lhs: ClipRowView, rhs: ClipRowView) -> Bool {
        lhs.item == rhs.item
            && lhs.rowIndex == rhs.rowIndex
            && lhs.isSelected == rhs.isSelected
            && lhs.highlightKeywords == rhs.highlightKeywords
    }

    var body: some View {
        HStack(spacing: 8) {
            // 来源应用图标（20pt）
            Image(nsImage: AppIconCache.shared.icon(forBundleID: item.sourceBundleID))
                .resizable()
                .interpolation(.high)
                .frame(width: 20, height: 20)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

            // 按内容类型展示辅助图标或小缩略图
            leadingContentAccessory

            // 首行摘要（13pt，单行省略号，搜索命中关键词加粗并用强调色标出）
            Text(highlightedSummary)
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            // 行尾置顶图钉图标
            if item.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.9) : Color.secondary)
            }

            // 仅当前结果集前 9 条（索引 0..<9）显示快捷键提示 ⌘1~⌘9
            if rowIndex < 9 {
                Text("⌘\(rowIndex + 1)")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected ? Color.accentColor : Color.clear)
        )
        .contentShape(Rectangle())
        .task(id: item.thumbnailPath) {
            guard item.type == .image, let path = item.thumbnailPath else {
                thumbnailImage = nil
                return
            }
            if let cached = thumbnailCache.cachedImage(for: path) {
                thumbnailImage = cached
            } else {
                thumbnailImage = await thumbnailCache.loadImage(relativePath: path)
            }
        }
    }

    @ViewBuilder
    private var leadingContentAccessory: some View {
        switch item.type {
        case .image:
            if let thumbnailImage {
                Image(nsImage: thumbnailImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.9) : Color.secondary)
                    .frame(width: 20, height: 20)
            }
        case .file:
            Image(systemName: "doc")
                .font(.system(size: 13))
                .foregroundStyle(isSelected ? Color.white.opacity(0.9) : Color.secondary)
                .frame(width: 16, height: 16)
        case .text, .richText:
            EmptyView()
        }
    }

    private var highlightedSummary: AttributedString {
        let displayText = item.previewText.isEmpty ? fallbackLabel : item.previewText
        var attributed = AttributedString(displayText)
        attributed.foregroundColor = isSelected ? Color.white : Color.primary

        guard !highlightKeywords.isEmpty else {
            return attributed
        }

        let ranges = HighlightRangeFinder.findRanges(in: displayText, keywords: highlightKeywords)
        for range in ranges {
            if let attrRange = Range(range, in: attributed) {
                attributed[attrRange].font = .system(size: 13, weight: .bold)
                if isSelected {
                    // 选中行背景本身已是强调色，使用反白加粗 + 下划线保持清晰辨识度
                    attributed[attrRange].foregroundColor = .white
                    attributed[attrRange].underlineStyle = .single
                } else {
                    attributed[attrRange].foregroundColor = .accentColor
                }
            }
        }
        return attributed
    }

    private var fallbackLabel: String {
        switch item.type {
        case .text, .richText: return "（空文本）"
        case .image: return "图片"
        case .file: return "文件"
        }
    }
}
