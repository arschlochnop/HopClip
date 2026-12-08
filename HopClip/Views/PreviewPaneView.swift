// PreviewPaneView.swift
// 右侧预览区（方案 A+）：独立订阅 PreviewStore + 轻透正文卡片 + 图片离线 OCR 文字卡片 + 底部常驻方案 B 轻底细描边操作按钮条

import AppKit
import HopClipCore
import SwiftUI

/// 右侧详情预览区视图
struct PreviewPaneView: View {
    @ObservedObject var previewStore: PreviewStore
    let onPasteOriginal: (Int64) -> Void
    let onPastePlainText: (Int64) -> Void
    let onCopyOnly: (Int64) -> Void
    let onCopyOCRText: (Int64) -> Void
    let onTogglePin: (Int64) -> Void
    let onDelete: (Int64) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            if let snapshot = previewStore.snapshot {
                // 顶部元信息头
                MetadataHeaderView(detail: snapshot.detail)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 8)

                // 主内容区
                contentArea(snapshot: snapshot)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                Rectangle()
                    .fill(HopClipSurface.hairlineBorder(for: colorScheme))
                    .frame(height: 1)

                // 底部常驻操作按钮条（方案 B 轻底细描边按钮 + 品牌蓝粘贴主按钮）
                PreviewActionBar(
                    detail: snapshot.detail,
                    onPasteOriginal: { onPasteOriginal(snapshot.detail.id) },
                    onPastePlainText: { onPastePlainText(snapshot.detail.id) },
                    onCopyOnly: { onCopyOnly(snapshot.detail.id) },
                    onCopyOCRText: { onCopyOCRText(snapshot.detail.id) },
                    onTogglePin: { onTogglePin(snapshot.detail.id) },
                    onDelete: { onDelete(snapshot.detail.id) }
                )
            } else if previewStore.isLoading {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "rectangle.and.text.magnifyingglass")
                        .font(.system(size: 24))
                        .foregroundStyle(.tertiary)
                    Text("选择一条记录以预览与操作")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private func contentArea(snapshot: PreviewSnapshot) -> some View {
        switch snapshot.detail.type {
        case .text, .richText:
            textPreview(snapshot: snapshot)
        case .image:
            imagePreview(snapshot: snapshot)
        case .file:
            filePreview(snapshot: snapshot)
        }
    }

    private static let emptyAttributedText = NSAttributedString(string: "")

    // MARK: - 文本预览（原生 NSTextView 非连续视口懒排版，装入方案 A+ 轻透卡片）

    private func textPreview(snapshot: PreviewSnapshot) -> some View {
        let attr = snapshot.nsAttributedText ?? Self.emptyAttributedText
        return VStack(spacing: 8) {
            if snapshot.isTextTruncated {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                    Text("内容较长，预览仅显示前 20,000 字符；粘贴时将使用完整原文")
                        .font(.system(size: 11))
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(HopClipSurface.subBarFill(for: colorScheme))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(HopClipSurface.hairlineBorder(for: colorScheme), lineWidth: 1)
                )
            }

            FastPreviewTextView(
                attributedText: attr,
                contentToken: ObjectIdentifier(attr)
            )
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(HopClipSurface.cardFill(for: colorScheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(HopClipSurface.hairlineBorder(for: colorScheme), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    // MARK: - 图片预览 + 离线 OCR 文字卡片

    private func imagePreview(snapshot: PreviewSnapshot) -> some View {
        VStack(spacing: 10) {
            // 上部：图片缩放预览卡片
            Group {
                if let image = snapshot.image {
                    GeometryReader { geo in
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(
                                maxWidth: max(1, geo.size.width - 20),
                                maxHeight: max(1, geo.size.height - 20)
                            )
                            .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
                    }
                } else {
                    Text("图片文件不可用")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(HopClipSurface.cardFill(for: colorScheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(HopClipSurface.hairlineBorder(for: colorScheme), lineWidth: 1)
            )

            // 下部：离线 OCR 识别结果卡片
            if let ocrAttr = snapshot.attributedOCRText {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        HStack(spacing: 5) {
                            Text("离线 OCR")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.14))
                                )
                            Text("已提取文字（支持全文搜索）")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            onCopyOCRText(snapshot.detail.id)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 10.5))
                                Text("复制文字")
                            }
                        }
                        .buttonStyle(HopClipSoftButtonStyle(horizontalPadding: 8, verticalPadding: 3))
                    }

                    ScrollView(.vertical) {
                        Text(ocrAttr)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 82)
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(HopClipSurface.cardFill(for: colorScheme))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(HopClipSurface.hairlineBorder(for: colorScheme), lineWidth: 1)
                )
            } else if snapshot.detail.ocrStatus == .pending {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("正在后台离线识别图片文字…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(HopClipSurface.subBarFill(for: colorScheme))
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    // MARK: - 文件预览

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
            .padding(12)
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(HopClipSurface.cardFill(for: colorScheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(HopClipSurface.hairlineBorder(for: colorScheme), lineWidth: 1)
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    private func fileIcon(for entry: PreviewFileEntry) -> NSImage {
        if entry.exists {
            return NSWorkspace.shared.icon(forFile: entry.path)
        }
        return NSImage(systemSymbolName: "doc.badge.ellipsis", accessibilityDescription: nil)
            ?? NSImage(size: NSSize(width: 24, height: 24))
    }
}

// MARK: - 高性能原生文本预览（NSScrollView + NSTextView 非连续视口懒排版，3ms 内切换 20,000 字大文本）

private struct FastPreviewTextView: NSViewRepresentable {
    let attributedText: NSAttributedString
    let contentToken: ObjectIdentifier

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay

        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.drawsBackground = false
        textView.usesFindBar = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.textContainerInset = NSSize(width: 10, height: 12)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        // 关键性能优化：开启非连续布局，仅排版当前可见视口的 ~25 行，大文本 0 卡顿
        textView.layoutManager?.allowsNonContiguousLayout = true

        scrollView.documentView = textView
        context.coordinator.textView = textView
        applyTextIfNeeded(to: scrollView, coordinator: context.coordinator)
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        applyTextIfNeeded(to: nsView, coordinator: context.coordinator)
    }

    private func applyTextIfNeeded(to scrollView: NSScrollView, coordinator: Coordinator) {
        guard coordinator.lastToken != contentToken, let textView = coordinator.textView else {
            return
        }
        coordinator.lastToken = contentToken

        if let storage = textView.textStorage {
            storage.beginEditing()
            storage.setAttributedString(attributedText)
            storage.endEditing()
        }

        // 切换条目后平滑归位到顶部（无动画，防止滚动残影）
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    final class Coordinator {
        weak var textView: NSTextView?
        var lastToken: ObjectIdentifier?
    }
}

// MARK: - 顶部元信息头

private struct MetadataHeaderView: View {
    let detail: ClipItem

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .medium
        return formatter
    }()

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: AppIconCache.shared.icon(forBundleID: detail.sourceBundleID))
                .resizable()
                .interpolation(.high)
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                Text(primaryTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(metadataSubtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
    }

    private var primaryTitle: String {
        if let title = detail.title, !title.isEmpty {
            return title
        }
        return detail.sourceAppName ?? detail.sourceBundleID ?? "未知应用"
    }

    private var metadataSubtitle: String {
        var parts: [String] = []
        if detail.title?.isEmpty == false {
            parts.append(detail.sourceAppName ?? detail.sourceBundleID ?? "未知应用")
        }
        parts.append(Self.dateFormatter.string(from: Date(timeIntervalSince1970: detail.lastUsedAt)))

        switch detail.type {
        case .text:
            let chars = detail.charCount ?? detail.textContent?.count ?? 0
            parts.append("\(chars.formatted()) 字符")
        case .richText:
            let chars = detail.charCount ?? detail.textContent?.count ?? 0
            let formatTag = detail.richFormat?.rawValue.uppercased() ?? "富文本"
            parts.append("\(formatTag) · \(chars.formatted()) 字符")
        case .image:
            let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(detail.byteSize), countStyle: .file)
            if let w = detail.imageWidth, let h = detail.imageHeight {
                parts.append("\(w)×\(h) · \(sizeStr)")
            } else {
                parts.append(sizeStr)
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

// MARK: - 底部常驻操作按钮条（方案 B 轻底细描边按钮 + 品牌蓝粘贴主按钮）

private struct PreviewActionBar: View {
    let detail: ClipItem
    let onPasteOriginal: () -> Void
    let onPastePlainText: () -> Void
    let onCopyOnly: () -> Void
    let onCopyOCRText: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var hasOCR: Bool {
        detail.type == .image
            && detail.ocrStatus == .completed
            && !(detail.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    var body: some View {
        HStack(spacing: 8) {
            // 主按钮组合：粘贴 + 原生 NSMenu 下拉（纯白箭头，向上弹出）
            HStack(spacing: 0) {
                Button {
                    onPasteOriginal()
                } label: {
                    Text(detail.type == .image ? "粘贴图片" : "粘贴")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6)
                        .fixedSize()
                }
                .buttonStyle(.plain)

                Rectangle()
                    .fill(Color.white.opacity(0.24))
                    .frame(width: 1, height: 16)

                HopClipNativeMenuButton(
                    entries: {
                        [
                            NativeMenuEntry(title: "原样粘贴", symbolName: "doc.on.clipboard", action: onPasteOriginal),
                            NativeMenuEntry(title: "粘贴为纯文本", symbolName: "text.alignleft", action: onPastePlainText),
                            NativeMenuEntry(title: "仅复制到剪贴板", symbolName: "doc.on.doc", action: onCopyOnly)
                        ]
                    },
                    placement: .above,
                    isSoftButton: false
                ) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                }
                .fixedSize()
            }
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(HopClipSurface.brandBlueGradient)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.20), lineWidth: 1)
            )
            .fixedSize()

            Spacer(minLength: 4)

            // 次级按钮（方案 B 轻底细描边）
            Button {
                onCopyOnly()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11))
                    Text("复制")
                }
            }
            .buttonStyle(HopClipSoftButtonStyle(horizontalPadding: 9, verticalPadding: 5))

            if hasOCR {
                Button {
                    onCopyOCRText()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "text.viewfinder")
                            .font(.system(size: 11))
                        Text("OCR文字")
                    }
                }
                .buttonStyle(HopClipSoftButtonStyle(horizontalPadding: 9, verticalPadding: 5))
            }

            Button {
                onTogglePin()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: detail.isPinned ? "star.fill" : "star")
                        .font(.system(size: 11))
                    Text(detail.isPinned ? "已置顶" : "置顶")
                }
            }
            .buttonStyle(HopClipSoftButtonStyle(
                isActive: detail.isPinned,
                accentTint: .orange,
                horizontalPadding: 9,
                verticalPadding: 5
            ))

            Button {
                onDelete()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.red.opacity(0.88))
            }
            .buttonStyle(HopClipSoftButtonStyle(horizontalPadding: 8, verticalPadding: 5))
            .help("删除该条目")
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(HopClipSurface.subBarFill(for: colorScheme))
    }
}
