// ClipRowView.swift
// 左侧列表单行视图（方案 A+）：行高 46pt 双行布局 + 柔和半透品牌蓝选中态 + OCR 徽标与片段高亮 + 暖琥珀置顶星标

import AppKit
import HopClipCore
import SwiftUI

/// 历史列表单行条目视图（遵守 Equatable，选中切换时仅重绘发生变化的 2 行而非整页 50 行）
struct ClipRowView: View, Equatable {
    let item: ClipListItem
    let tags: [ClipTag]
    let rowIndex: Int
    let isSelected: Bool
    let highlightKeywords: [String]
    let thumbnailCache: ThumbnailImageCache

    @Environment(\.colorScheme) private var colorScheme
    @State private var thumbnailImage: NSImage?

    static func == (lhs: ClipRowView, rhs: ClipRowView) -> Bool {
        lhs.item == rhs.item
            && lhs.tags == rhs.tags
            && lhs.rowIndex == rhs.rowIndex
            && lhs.isSelected == rhs.isSelected
            && lhs.highlightKeywords == rhs.highlightKeywords
    }

    var body: some View {
        HStack(spacing: 9) {
            leadingIconOrThumbnail

            VStack(alignment: .leading, spacing: 2) {
                // 第一行：置顶星标 + 标题/首行摘要 + OCR 徽标
                HStack(spacing: 5) {
                    if item.isPinned {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Color.orange)
                    }

                    Text(highlightedPrimaryLine)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if item.hasOCRText {
                        Text("OCR")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.14))
                            )
                    }
                }

                // 第二行：来源应用名（或副摘要）+ 右侧自定义标签彩色圆点
                HStack(spacing: 6) {
                    Text(highlightedSecondaryLine)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if !tags.isEmpty {
                        Spacer(minLength: 4)
                        HStack(spacing: 4) {
                            ForEach(tags.prefix(4)) { tag in
                                Circle()
                                    .fill(Color(hex: tag.colorHex))
                                    .frame(width: 6, height: 6)
                                    .help(tag.name)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 右侧快捷键提示：置顶专属热键（如 ⌥A）优先，否则前 9 条显示 ⌘1~⌘9
            if item.isPinned, let shortcut = item.pinShortcut, !shortcut.isEmpty {
                Text("⌥\(shortcut)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(colorScheme == .dark ? HopClipSurface.brandBlueTextDark : HopClipSurface.brandBlueTextLight)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(HopClipSurface.selectedRowFill(for: colorScheme))
                    )
                    .fixedSize()
            } else if rowIndex < 9 {
                Text("⌘\(rowIndex + 1)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 46)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? HopClipSurface.selectedRowFill(for: colorScheme) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    isSelected ? HopClipSurface.selectedRowBorder(for: colorScheme) : Color.clear,
                    lineWidth: 1
                )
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
    private var leadingIconOrThumbnail: some View {
        if item.type == .image, let thumbnailImage {
            Image(nsImage: thumbnailImage)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                )
        } else {
            ZStack(alignment: .bottomTrailing) {
                Image(nsImage: AppIconCache.shared.icon(forBundleID: item.sourceBundleID))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 22, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

                if item.type == .image || item.type == .file {
                    Image(systemName: item.type == .image ? "photo.fill" : "doc.fill")
                        .font(.system(size: 8.5))
                        .foregroundStyle(.secondary)
                        .padding(1.5)
                        .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                        .offset(x: 3, y: 3)
                }
            }
            .frame(width: 26, height: 26)
        }
    }

    private var highlightedPrimaryLine: AttributedString {
        let raw: String
        if let title = item.title, !title.isEmpty {
            raw = title
        } else if item.hasOCRText, let ocr = item.ocrPreview {
            raw = collapsedSingleLine(ocr)
        } else if !item.previewText.isEmpty {
            raw = item.previewText
        } else {
            raw = fallbackLabel
        }
        return makeHighlighted(raw, fontSize: 12.5, baseColor: .primary)
    }

    private var highlightedSecondaryLine: AttributedString {
        let appLabel = item.sourceAppName ?? item.sourceBundleID ?? "未知应用"
        if item.title?.isEmpty == false {
            let snippet = item.hasOCRText ? collapsedSingleLine(item.ocrPreview ?? "") : item.previewText
            return makeHighlighted(snippet.isEmpty ? appLabel : snippet, fontSize: 11, baseColor: .secondary)
        }
        if item.type == .image, let w = item.imageWidth, let h = item.imageHeight {
            return AttributedString("\(appLabel) · \(w)×\(h)")
        }
        return AttributedString(appLabel)
    }

    private func makeHighlighted(_ text: String, fontSize: CGFloat, baseColor: Color) -> AttributedString {
        var attributed = AttributedString(text)
        attributed.foregroundColor = baseColor
        guard !highlightKeywords.isEmpty else { return attributed }

        let ranges = HighlightRangeFinder.findRanges(in: text, keywords: highlightKeywords)
        for range in ranges {
            if let attrRange = Range(range, in: attributed) {
                attributed[attrRange].font = .system(size: fontSize, weight: .bold)
                attributed[attrRange].foregroundColor = .accentColor
            }
        }
        return attributed
    }

    private func collapsedSingleLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var fallbackLabel: String {
        switch item.type {
        case .text, .richText: return "（空文本）"
        case .image: return "图片"
        case .file: return "文件"
        }
    }
}
