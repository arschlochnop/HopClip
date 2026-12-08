// PreviewPaneView.swift
// 右侧预览区（SPEC 4.5）：等宽 12pt 文本（前 2 万字符截断提示）/ 等比居中图片 / 文件完整路径列表 + 底部 28pt 信息栏

import AppKit
import HopClipCore
import SwiftUI

/// 右侧详情预览区视图
struct PreviewPaneView: View {
    @ObservedObject var viewModel: PanelViewModel

    var body: some View {
        VStack(spacing: 0) {
            contentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let detail = viewModel.selectedDetail {
                Divider()
                MetadataFooterBar(detail: detail)
            }
        }
    }

    @ViewBuilder
    private var contentArea: some View {
        if let detail = viewModel.selectedDetail {
            switch detail.type {
            case .text, .richText:
                textPreview(detail: detail)
            case .image:
                imagePreview
            case .file:
                filePreview
            }
        } else if viewModel.isLoadingPreview {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Text("选择一条记录以预览")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - 文本预览（12pt 等宽，保留换行缩进，超 2 万字符提示已截断）

    private func textPreview(detail: ClipItem) -> some View {
        VStack(spacing: 0) {
            if viewModel.isPreviewTruncated {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                    Text("内容较长，预览仅显示前 20,000 字符；粘贴时将使用完整原文")
                        .font(.system(size: 11))
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.04))

                Divider()
            }

            ScrollView([.vertical]) {
                Text(highlightedPreviewText)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(14)
            }
        }
    }

    /// 预览区文本高亮（仅对当前已截断的 <=20,000 字符渲染切片计算）
    private var highlightedPreviewText: AttributedString {
        let raw = viewModel.previewText ?? ""
        var attributed = AttributedString(raw)
        attributed.foregroundColor = .primary

        let keywords = viewModel.activeQuery.keywords
        guard !keywords.isEmpty, !raw.isEmpty else {
            return attributed
        }

        let ranges = HighlightRangeFinder.findRanges(in: raw, keywords: keywords)
        for range in ranges {
            if let attrRange = Range(range, in: attributed) {
                attributed[attrRange].font = .system(size: 12, weight: .bold, design: .monospaced)
                attributed[attrRange].foregroundColor = .accentColor
            }
        }
        return attributed
    }

    // MARK: - 图片预览（等比缩放居中显示）

    private var imagePreview: some View {
        Group {
            if let image = viewModel.previewImage {
                GeometryReader { geo in
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(
                            maxWidth: max(1, geo.size.width - 28),
                            maxHeight: max(1, geo.size.height - 28)
                        )
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
                }
            } else if viewModel.isLoadingPreview {
                ProgressView()
                    .controlSize(.small)
            } else {
                Text("图片文件不可用")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 文件预览（图标 + 完整路径列表，原文件不存在时明确提示）

    private var filePreview: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(viewModel.previewFileEntries) { entry in
                    HStack(alignment: .top, spacing: 10) {
                        Image(nsImage: fileIcon(for: entry))
                            .resizable()
                            .frame(width: 24, height: 24)
                            .opacity(entry.exists ? 1.0 : 0.45)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(entry.fileName)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(entry.exists ? Color.primary : Color.secondary)

                                if !entry.exists {
                                    Text("原文件不存在")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .fill(Color.primary.opacity(0.08))
                                        )
                                }
                            }

                            Text(entry.path)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(14)
        }
    }

    private func fileIcon(for entry: PreviewFileEntry) -> NSImage {
        if entry.exists {
            return NSWorkspace.shared.icon(forFile: entry.path)
        }
        return NSImage(systemSymbolName: "doc.badge.ellipsis", accessibilityDescription: nil)
            ?? NSImage(size: NSSize(width: 24, height: 24))
    }
}

/// 预览区底部 28pt 信息栏（SPEC 4.5：来源应用 · 复制时间 · 字符数/尺寸 · 使用次数）
private struct MetadataFooterBar: View {
    let detail: ClipItem

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .medium
        return formatter
    }()

    var body: some View {
        HStack(spacing: 6) {
            Text(metadataSummary)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: 28)
    }

    private var metadataSummary: String {
        var parts: [String] = []

        // 1. 来源应用
        let appName = detail.sourceAppName ?? detail.sourceBundleID ?? "未知应用"
        parts.append(appName)

        // 2. 复制时间
        let date = Date(timeIntervalSince1970: detail.lastUsedAt)
        parts.append(Self.dateFormatter.string(from: date))

        // 3. 字符数 / 尺寸 / 文件数
        switch detail.type {
        case .text:
            let chars = detail.charCount ?? detail.textContent?.count ?? 0
            parts.append("\(chars.formatted()) 字符")
        case .richText:
            let chars = detail.charCount ?? detail.textContent?.count ?? 0
            let formatTag = detail.richFormat?.rawValue.uppercased() ?? "富文本"
            parts.append("\(formatTag) · \(chars.formatted()) 字符")
        case .image:
            if let w = detail.imageWidth, let h = detail.imageHeight {
                parts.append("\(w)×\(h) · \(ByteCountFormatter.string(fromByteCount: Int64(detail.byteSize), countStyle: .file))")
            } else {
                parts.append(ByteCountFormatter.string(fromByteCount: Int64(detail.byteSize), countStyle: .file))
            }
        case .file:
            let count = (detail.textContent ?? "")
                .split(separator: "\n", omittingEmptySubsequences: true)
                .count
            parts.append("\(count) 个文件")
        }

        // 4. 使用次数
        parts.append("使用 \(detail.useCount) 次")

        return parts.joined(separator: " · ")
    }
}
