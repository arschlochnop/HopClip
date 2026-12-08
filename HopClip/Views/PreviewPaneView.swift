// PreviewPaneView.swift
// 右侧预览区（SPEC 4.5）：只订阅独立的 PreviewStore（不触发左侧列表重绘），直接渲染后台预计算好的高亮文本与下采样图片

import AppKit
import HopClipCore
import SwiftUI

/// 右侧详情预览区视图
struct PreviewPaneView: View {
    @ObservedObject var previewStore: PreviewStore

    var body: some View {
        VStack(spacing: 0) {
            contentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let detail = previewStore.snapshot?.detail {
                Divider()
                MetadataFooterBar(detail: detail)
            }
        }
    }

    @ViewBuilder
    private var contentArea: some View {
        if let snapshot = previewStore.snapshot {
            switch snapshot.detail.type {
            case .text, .richText:
                textPreview(snapshot: snapshot)
            case .image:
                imagePreview(snapshot: snapshot)
            case .file:
                filePreview(snapshot: snapshot)
            }
        } else if previewStore.isLoading {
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

    private func textPreview(snapshot: PreviewSnapshot) -> some View {
        VStack(spacing: 0) {
            if snapshot.isTextTruncated {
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
                Text(snapshot.attributedText ?? AttributedString(""))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(14)
            }
        }
    }

    // MARK: - 图片预览（等比缩放居中显示）

    private func imagePreview(snapshot: PreviewSnapshot) -> some View {
        Group {
            if let image = snapshot.image {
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
            } else {
                Text("图片文件不可用")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 文件预览（图标 + 完整路径列表，原文件不存在时明确提示）

    private func filePreview(snapshot: PreviewSnapshot) -> some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(snapshot.fileEntries) { entry in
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

        let appName = detail.sourceAppName ?? detail.sourceBundleID ?? "未知应用"
        parts.append(appName)

        let date = Date(timeIntervalSince1970: detail.lastUsedAt)
        parts.append(Self.dateFormatter.string(from: date))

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

        parts.append("使用 \(detail.useCount) 次")

        return parts.joined(separator: " · ")
    }
}
