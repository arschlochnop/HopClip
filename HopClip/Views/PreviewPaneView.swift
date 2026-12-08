// PreviewPaneView.swift
// 右侧预览区（方案 A+）：独立订阅 PreviewStore + 标签胶囊与 +标签按钮 + 非连续 NSTextView 3ms 大文本预览 + 就地编辑 + 图片 OCR 卡片与纠错 + 底部常驻方案 B 操作条

import AppKit
import HopClipCore
import SwiftUI

/// 右侧详情预览区视图
struct PreviewPaneView: View {
    @ObservedObject var previewStore: PreviewStore
    let tags: [ClipTag]
    let inlineEditMode: InlineEditMode?
    @Binding var inlineEditDraft: String
    let isOccludedByOverlay: Bool

    let onPasteOriginal: (Int64) -> Void
    let onPastePlainText: (Int64) -> Void
    let onCopyOnly: (Int64) -> Void
    let onCopyOCRText: (Int64) -> Void
    let onTogglePin: (Int64) -> Void
    let onDelete: (Int64) -> Void
    let onOpenTagPicker: (Int64) -> Void
    let onOpenAliasEditor: (Int64) -> Void
    let onBeginInlineEdit: (Int64) -> Void
    let onCancelInlineEdit: () -> Void
    let onSaveInlineEdit: (Bool) -> Void

    @Environment(\.colorScheme) private var colorScheme

    private static let emptyAttributedText = NSAttributedString(string: "")

    var body: some View {
        VStack(spacing: 0) {
            if let snapshot = previewStore.snapshot {
                let isEditingCurrent = inlineEditMode?.clipID == snapshot.detail.id

                // 顶部元信息头 + 标签胶囊 +「+ 标签」按钮
                MetadataHeaderView(
                    detail: snapshot.detail,
                    tags: tags,
                    onOpenTagPicker: { onOpenTagPicker(snapshot.detail.id) }
                )
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)

                // 主内容区（或就地编辑态）
                if isEditingCurrent, let editMode = inlineEditMode {
                    inlineEditorView(mode: editMode)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    contentArea(snapshot: snapshot)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                Rectangle()
                    .fill(HopClipSurface.hairlineBorder(for: colorScheme))
                    .frame(height: 1)

                // 底部常驻操作按钮条（编辑态 / 常规态）
                if isEditingCurrent, let editMode = inlineEditMode {
                    InlineEditActionBar(
                        mode: editMode,
                        onCancel: onCancelInlineEdit,
                        onSave: { onSaveInlineEdit(false) },
                        onSaveAndPaste: { onSaveInlineEdit(true) }
                    )
                } else {
                    PreviewActionBar(
                        detail: snapshot.detail,
                        onPasteOriginal: { onPasteOriginal(snapshot.detail.id) },
                        onPastePlainText: { onPastePlainText(snapshot.detail.id) },
                        onCopyOnly: { onCopyOnly(snapshot.detail.id) },
                        onCopyOCRText: { onCopyOCRText(snapshot.detail.id) },
                        onBeginInlineEdit: { onBeginInlineEdit(snapshot.detail.id) },
                        onOpenAliasEditor: { onOpenAliasEditor(snapshot.detail.id) },
                        onTogglePin: { onTogglePin(snapshot.detail.id) },
                        onDelete: { onDelete(snapshot.detail.id) }
                    )
                }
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

    // MARK: - 就地编辑视图（文本 / 截图 OCR 纠错）

    private func inlineEditorView(mode: InlineEditMode) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "pencil")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(colorScheme == .dark ? HopClipSurface.brandBlueTextDark : HopClipSurface.brandBlueTextLight)
                switch mode {
                case .text(_, let wasRichText):
                    Text(wasRichText ? "就地编辑（富文本保存后将转为纯文本，并同步全文索引）" : "就地编辑内容（保存后自动同步全文索引）")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                case .ocr:
                    Text("编辑截图 OCR 识别文字（保存后立即更新搜索索引）")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            EditablePreviewTextView(
                text: $inlineEditDraft,
                isOccludedByOverlay: isOccludedByOverlay
            )
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(HopClipSurface.cardFill(for: colorScheme))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(HopClipSurface.brandBlue.opacity(0.75), lineWidth: 1.5)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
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

    // MARK: - 文本预览（原生 NSTextView 非连续视口懒排版，装入方案 A+ 轻透卡片）

    private func textPreview(snapshot: PreviewSnapshot) -> some View {
        let attr = snapshot.nsAttributedText ?? Self.emptyAttributedText
        return VStack(spacing: 8) {
            if snapshot.isTextTruncated {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                    Text("内容较长，预览仅显示前 20,000 字符；粘贴与编辑均使用完整原文")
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
                contentToken: ObjectIdentifier(attr),
                isOccludedByOverlay: isOccludedByOverlay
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

            // 下部：离线 OCR 识别结果卡片（支持复制与手动纠错）
            if let ocrAttr = snapshot.attributedOCRText {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        HStack(spacing: 5) {
                            Text("离线 OCR")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(colorScheme == .dark ? HopClipSurface.brandBlueTextDark : HopClipSurface.brandBlueTextLight)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(HopClipSurface.selectedRowFill(for: colorScheme))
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

                        Button("纠错") {
                            onBeginInlineEdit(snapshot.detail.id)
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
                    .scrollIndicators(.hidden)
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
        .scrollIndicators(.hidden)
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

// MARK: - 可被浮层遮挡的 AppKit 滚动/文本视图（防止底层 I-Beam 光标穿透到管理标签/别名弹窗）

private final class OccludableClipView: NSClipView {
    var isOccludedByOverlay: Bool = false {
        didSet {
            guard oldValue != isOccludedByOverlay else { return }
            documentCursor = isOccludedByOverlay ? nil : .iBeam
            if isOccludedByOverlay {
                discardCursorRects()
            }
            window?.invalidateCursorRects(for: self)
        }
    }

    override func resetCursorRects() {
        if isOccludedByOverlay {
            discardCursorRects()
            return
        }
        super.resetCursorRects()
    }

    override func cursorUpdate(with event: NSEvent) {
        if isOccludedByOverlay {
            NSCursor.arrow.set()
            return
        }
        super.cursorUpdate(with: event)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if isOccludedByOverlay {
            return nil
        }
        return super.hitTest(point)
    }
}

private final class OccludableScrollView: NSScrollView {
    var isOccludedByOverlay: Bool = false {
        didSet {
            guard oldValue != isOccludedByOverlay else { return }
            (contentView as? OccludableClipView)?.isOccludedByOverlay = isOccludedByOverlay
            documentCursor = isOccludedByOverlay ? nil : .iBeam
            if isOccludedByOverlay {
                discardCursorRects()
                NSCursor.arrow.set()
            }
            window?.invalidateCursorRects(for: self)
            window?.invalidateCursorRects(for: contentView)
            DispatchQueue.main.async { [weak self] in
                self?.window?.resetCursorRects()
                if self?.isOccludedByOverlay == true {
                    NSCursor.arrow.set()
                }
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let clipView = OccludableClipView(frame: NSRect(origin: .zero, size: frameRect.size))
        clipView.drawsBackground = false
        clipView.autoresizingMask = [.width, .height]
        contentView = clipView
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func resetCursorRects() {
        if isOccludedByOverlay {
            discardCursorRects()
            return
        }
        super.resetCursorRects()
    }

    override func cursorUpdate(with event: NSEvent) {
        if isOccludedByOverlay {
            NSCursor.arrow.set()
            return
        }
        super.cursorUpdate(with: event)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if isOccludedByOverlay {
            return nil
        }
        return super.hitTest(point)
    }
}

private final class OccludableNSTextView: NSTextView {
    var shouldAllowSelection: Bool = true
    var shouldAllowEditing: Bool = false

    var isOccludedByOverlay: Bool = false {
        didSet {
            guard oldValue != isOccludedByOverlay else { return }
            if isOccludedByOverlay {
                if window?.firstResponder === self {
                    window?.makeFirstResponder(nil)
                }
                isEditable = false
                isSelectable = false
                discardCursorRects()
                NSCursor.arrow.set()
            } else {
                isSelectable = shouldAllowSelection
                isEditable = shouldAllowEditing
            }
            window?.invalidateCursorRects(for: self)
        }
    }

    override func resetCursorRects() {
        if isOccludedByOverlay {
            discardCursorRects()
            return
        }
        super.resetCursorRects()
    }

    override func cursorUpdate(with event: NSEvent) {
        if isOccludedByOverlay {
            NSCursor.arrow.set()
            return
        }
        super.cursorUpdate(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        if isOccludedByOverlay {
            return
        }
        super.mouseMoved(with: event)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if isOccludedByOverlay {
            return nil
        }
        return super.hitTest(point)
    }
}

// MARK: - 高性能原生只读文本预览（NSScrollView + NSTextView 非连续视口懒排版）

private struct FastPreviewTextView: NSViewRepresentable {
    let attributedText: NSAttributedString
    let contentToken: ObjectIdentifier
    let isOccludedByOverlay: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> OccludableScrollView {
        let scrollView = OccludableScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay

        let textView = OccludableNSTextView()
        textView.shouldAllowSelection = true
        textView.shouldAllowEditing = false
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
        textView.layoutManager?.allowsNonContiguousLayout = true

        scrollView.documentView = textView
        scrollView.isOccludedByOverlay = isOccludedByOverlay
        textView.isOccludedByOverlay = isOccludedByOverlay
        context.coordinator.textView = textView
        applyTextIfNeeded(to: scrollView, coordinator: context.coordinator)
        return scrollView
    }

    func updateNSView(_ nsView: OccludableScrollView, context: Context) {
        nsView.isOccludedByOverlay = isOccludedByOverlay
        context.coordinator.textView?.isOccludedByOverlay = isOccludedByOverlay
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

        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    final class Coordinator {
        weak var textView: OccludableNSTextView?
        var lastToken: ObjectIdentifier?
    }
}

// MARK: - 原生可编辑文本视图（供就地编辑与 OCR 纠错使用，兼容中文 IME 与非连续排版）

private struct EditablePreviewTextView: NSViewRepresentable {
    @Binding var text: String
    let isOccludedByOverlay: Bool

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> OccludableScrollView {
        let scrollView = OccludableScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay

        let textView = OccludableNSTextView()
        textView.shouldAllowSelection = true
        textView.shouldAllowEditing = true
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.drawsBackground = false
        textView.allowsUndo = true
        textView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textColor = .labelColor
        textView.insertionPointColor = .controlAccentColor
        textView.textContainerInset = NSSize(width: 10, height: 12)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.string = text
        textView.delegate = context.coordinator

        scrollView.documentView = textView
        scrollView.isOccludedByOverlay = isOccludedByOverlay
        textView.isOccludedByOverlay = isOccludedByOverlay
        DispatchQueue.main.async {
            if !isOccludedByOverlay {
                textView.window?.makeFirstResponder(textView)
            }
        }
        return scrollView
    }

    func updateNSView(_ nsView: OccludableScrollView, context: Context) {
        nsView.isOccludedByOverlay = isOccludedByOverlay
        guard let textView = nsView.documentView as? OccludableNSTextView else { return }
        textView.isOccludedByOverlay = isOccludedByOverlay
        if textView.string != text {
            textView.string = text
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding var text: String
        init(text: Binding<String>) { _text = text }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            if text != textView.string {
                text = textView.string
            }
        }
    }
}

// MARK: - 顶部元信息头 + 标签胶囊

private struct MetadataHeaderView: View {
    let detail: ClipItem
    let tags: [ClipTag]
    let onOpenTagPicker: () -> Void

    @Environment(\.colorScheme) private var colorScheme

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
                HStack(spacing: 6) {
                    Text(primaryTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    if detail.isPinned, let shortcut = detail.pinShortcut, !shortcut.isEmpty {
                        Text("⌥\(shortcut)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(colorScheme == .dark ? HopClipSurface.brandBlueTextDark : HopClipSurface.brandBlueTextLight)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(HopClipSurface.selectedRowFill(for: colorScheme))
                            )
                    }
                }
                Text(metadataSubtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            // 已有标签胶囊（最多展示 2 个，超出显示 +N）+「+ 标签」按钮
            HStack(spacing: 5) {
                ForEach(tags.prefix(2)) { tag in
                    HStack(spacing: 4) {
                        Circle()
                            .fill(Color(hex: tag.colorHex))
                            .frame(width: 6, height: 6)
                        Text(tag.name)
                            .font(.system(size: 11))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 999, style: .continuous)
                            .fill(HopClipSurface.softFill(for: colorScheme))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 999, style: .continuous)
                            .strokeBorder(HopClipSurface.softBorder(for: colorScheme), lineWidth: 1)
                    )
                }
                if tags.count > 2 {
                    Text("+\(tags.count - 2)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }

                Button {
                    onOpenTagPicker()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("标签")
                            .font(.system(size: 11))
                    }
                }
                .buttonStyle(HopClipSoftButtonStyle(isPill: true, horizontalPadding: 8, verticalPadding: 3))
            }
            .fixedSize()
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
            let chars = detail.charCount ?? 0
            parts.append("\(chars.formatted()) 字符")
        case .richText:
            let chars = detail.charCount ?? 0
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

// MARK: - 就地编辑态底部栏

private struct InlineEditActionBar: View {
    let mode: InlineEditMode
    let onCancel: () -> Void
    let onSave: () -> Void
    let onSaveAndPaste: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 8) {
            Text("Esc 取消 · ⌘Enter 保存")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Button("取消", action: onCancel)
                .buttonStyle(HopClipSoftButtonStyle(horizontalPadding: 11, verticalPadding: 5))
            Button("保存", action: onSave)
                .buttonStyle(HopClipSoftButtonStyle(isActive: true, horizontalPadding: 12, verticalPadding: 5))
            Button(action: onSaveAndPaste) {
                if case .ocr = mode {
                    Text("保存并复制")
                } else {
                    Text("保存并粘贴")
                }
            }
            .buttonStyle(HopClipSoftButtonStyle(isSolidPrimary: true, horizontalPadding: 13, verticalPadding: 5))
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(HopClipSurface.subBarFill(for: colorScheme))
    }
}

// MARK: - 常规态底部常驻操作按钮条（方案 B 轻底细描边按钮 + 品牌蓝粘贴主按钮）

private struct PreviewActionBar: View {
    let detail: ClipItem
    let onPasteOriginal: () -> Void
    let onPastePlainText: () -> Void
    let onCopyOnly: () -> Void
    let onCopyOCRText: () -> Void
    let onBeginInlineEdit: () -> Void
    let onOpenAliasEditor: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var hasOCR: Bool {
        detail.type == .image
            && detail.ocrStatus == .completed
            && !(detail.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    var body: some View {
        HStack(spacing: 6) {
            // 主按钮组合：粘贴 + 原生 NSMenu 下拉（纯白箭头，向上弹出）
            HStack(spacing: 0) {
                Button {
                    onPasteOriginal()
                } label: {
                    Text(detail.type == .image ? "粘贴图片" : "粘贴")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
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
                        .padding(.horizontal, 8)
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
            if detail.type == .text || detail.type == .richText {
                Button {
                    onBeginInlineEdit()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "pencil")
                            .font(.system(size: 11))
                        Text("编辑")
                    }
                }
                .buttonStyle(HopClipSoftButtonStyle(horizontalPadding: 9, verticalPadding: 5))
                .fixedSize()
            } else if hasOCR {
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
                .fixedSize()
            }

            Button {
                onOpenAliasEditor()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "tag.circle")
                        .font(.system(size: 11))
                    Text("别名")
                }
            }
            .buttonStyle(HopClipSoftButtonStyle(
                isActive: detail.title?.isEmpty == false,
                horizontalPadding: 9,
                verticalPadding: 5
            ))
            .fixedSize()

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
                accentTint: HopClipSurface.pinAmber,
                horizontalPadding: 9,
                verticalPadding: 5
            ))
            .fixedSize()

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
