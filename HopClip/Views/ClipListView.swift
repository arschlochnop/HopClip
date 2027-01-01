// ClipListView.swift
// 左侧懒加载分页结果列表：原生 mouseDown 0ms 单击/双击 + rightMouseDown 右键菜单 + NSTrackingArea 悬停自动切换

import AppKit
import HopClipCore
import SwiftUI

/// 记录上次键盘导航/唤出面板时的鼠标坐标，只有鼠标真正移动时才允许悬停自动切换，避免键盘滚动时静止光标抢回选中项
@MainActor
final class PointerHoverGate {
    static let shared = PointerHoverGate()
    private var anchorLocation: NSPoint = .zero

    /// 同步当前鼠标位置为静止锚点（面板刚唤出或键盘 ↑/↓ 移动时调用）
    func syncCurrentLocation() {
        anchorLocation = NSEvent.mouseLocation
    }

    /// 仅当鼠标实际发生位移（> 1pt）时返回 true 并更新锚点
    func consumeRealPointerMovement() -> Bool {
        let current = NSEvent.mouseLocation
        let dx = abs(current.x - anchorLocation.x)
        let dy = abs(current.y - anchorLocation.y)
        guard dx > 1.0 || dy > 1.0 else {
            return false
        }
        anchorLocation = current
        return true
    }
}

/// 列表右键菜单动作集合（由 RowInteractionNSView 在 rightMouseDown 时直接弹出原生 NSMenu）
struct RowContextActions {
    let isPinned: Bool
    let hasOCRText: Bool
    let canInlineEdit: Bool
    let onPasteOriginal: () -> Void
    let onPastePlainText: () -> Void
    let onCopyOnly: () -> Void
    let onCopyOCRText: () -> Void
    let onBeginInlineEdit: () -> Void
    let onOpenAliasEditor: () -> Void
    let onOpenTagPicker: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void
}

/// 左侧结果列表视图（方案 A+）
struct ClipListView: View {
    @ObservedObject var viewModel: PanelViewModel
    let onRowSingleClick: (ClipListItem) -> Void
    let onRowDoubleClick: (ClipListItem) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if viewModel.items.isEmpty && !viewModel.isLoadingPage {
                    VStack(spacing: 6) {
                        Spacer()
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 24))
                            .foregroundStyle(.tertiary)
                        Text(viewModel.emptyStateMessage)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical) {
                            LazyVStack(spacing: 3) {
                                ForEach(Array(viewModel.items.enumerated()), id: \.element.id) { index, item in
                                    ClipRowView(
                                        item: item,
                                        tags: viewModel.tags(for: item.id),
                                        rowIndex: index,
                                        isSelected: item.id == viewModel.selectedID,
                                        highlightKeywords: viewModel.activeQuery.keywords,
                                        thumbnailCache: viewModel.thumbnailCache
                                    )
                                    .equatable()
                                    .overlay {
                                        // 原生事件捕获：悬停自动切换 + 0ms 单击/双击 + 右键原生上下文菜单
                                        InstantRowInteractionCatcher(
                                            onHoverSelect: {
                                                // 就地编辑或打开浮层时暂停悬停切换，避免意外离开正在编辑的条目
                                                guard !viewModel.isInputCapturedBySubEditor else { return }
                                                viewModel.select(id: item.id, fromKeyboard: false)
                                            },
                                            onSingleClick: { onRowSingleClick(item) },
                                            onDoubleClick: { onRowDoubleClick(item) },
                                            contextActions: RowContextActions(
                                                isPinned: item.isPinned,
                                                hasOCRText: item.hasOCRText,
                                                canInlineEdit: item.type != .file,
                                                onPasteOriginal: { viewModel.pasteItem(id: item.id, asPlainText: false) },
                                                onPastePlainText: { viewModel.pasteItem(id: item.id, asPlainText: true) },
                                                onCopyOnly: { viewModel.copyItemOnly(id: item.id) },
                                                onCopyOCRText: { viewModel.copyOCRText(for: item.id) },
                                                onBeginInlineEdit: { viewModel.beginInlineEdit(for: item.id) },
                                                onOpenAliasEditor: { viewModel.openAliasEditor(for: item.id) },
                                                onOpenTagPicker: { viewModel.openTagPicker(for: item.id) },
                                                onTogglePin: { viewModel.togglePin(id: item.id) },
                                                onDelete: { viewModel.deleteItem(id: item.id) }
                                            )
                                        )
                                    }
                                    .id(item.id)
                                    .onAppear {
                                        viewModel.loadNextPageIfNeeded(currentItem: item)
                                    }
                                }

                                if viewModel.isLoadingPage && !viewModel.items.isEmpty {
                                    ProgressView()
                                        .controlSize(.small)
                                        .padding(.vertical, 8)
                                }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: viewModel.keyboardScrollTrigger) { _, _ in
                            guard let targetID = viewModel.selectedID else { return }
                            withAnimation(.none) {
                                proxy.scrollTo(targetID)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle()
                .fill(HopClipSurface.hairlineBorder(for: colorScheme))
                .frame(height: 1)

            // 列表底部轻提示条
            HStack {
                Text("右键条目展开全部操作")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("双击粘贴")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(HopClipSurface.subBarFill(for: colorScheme))
        }
    }
}

/// 轻量 AppKit 交互捕获视图：
/// - NSTrackingArea(.activeAlways) 在 non-activating NSPanel 内实时响应鼠标悬停切换；
/// - mouseDown 0ms 响应单击与双击；
/// - rightMouseDown 直接弹出原生 NSMenu 上下文菜单（绕开 SwiftUI contextMenu 在 non-activating panel 下的兼容问题）。
private struct InstantRowInteractionCatcher: NSViewRepresentable {
    let onHoverSelect: () -> Void
    let onSingleClick: () -> Void
    let onDoubleClick: () -> Void
    let contextActions: RowContextActions

    func makeNSView(context: Context) -> RowInteractionNSView {
        let view = RowInteractionNSView()
        view.onHoverSelect = onHoverSelect
        view.onSingleClick = onSingleClick
        view.onDoubleClick = onDoubleClick
        view.contextActions = contextActions
        return view
    }

    func updateNSView(_ nsView: RowInteractionNSView, context: Context) {
        nsView.onHoverSelect = onHoverSelect
        nsView.onSingleClick = onSingleClick
        nsView.onDoubleClick = onDoubleClick
        nsView.contextActions = contextActions
    }
}

private final class RowInteractionNSView: NSView {
    var onHoverSelect: (() -> Void)?
    var onSingleClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var contextActions: RowContextActions?

    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let options: NSTrackingArea.Options = [
            .mouseEnteredAndExited,
            .mouseMoved,
            .activeAlways,
            .inVisibleRect
        ]
        let area = NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        self.trackingArea = area
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseEntered(with event: NSEvent) {
        if PointerHoverGate.shared.consumeRealPointerMovement() {
            onHoverSelect?()
        }
    }

    override func mouseMoved(with event: NSEvent) {
        if PointerHoverGate.shared.consumeRealPointerMovement() {
            onHoverSelect?()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 {
            onDoubleClick?()
        } else {
            onSingleClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onSingleClick?()
        guard let actions = contextActions else { return }
        let menu = buildContextMenu(actions: actions)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    private func buildContextMenu(actions: RowContextActions) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        menu.addItem(makeItem(title: "原样粘贴", symbol: "doc.on.clipboard", action: #selector(handlePasteOriginal)))
        menu.addItem(makeItem(title: "粘贴为纯文本", symbol: "text.alignleft", action: #selector(handlePastePlainText)))
        menu.addItem(makeItem(title: "仅复制到剪贴板", symbol: "doc.on.doc", action: #selector(handleCopyOnly)))

        if actions.hasOCRText {
            menu.addItem(makeItem(title: "复制 OCR 识别文字", symbol: "text.viewfinder", action: #selector(handleCopyOCR)))
        }

        menu.addItem(.separator())

        if actions.canInlineEdit {
            menu.addItem(makeItem(title: "就地编辑…", symbol: "pencil", action: #selector(handleBeginInlineEdit)))
        }
        menu.addItem(makeItem(title: "设置别名与热键…", symbol: "tag.circle", action: #selector(handleOpenAliasEditor)))
        menu.addItem(makeItem(title: "管理标签…", symbol: "tag", action: #selector(handleOpenTagPicker)))

        menu.addItem(makeItem(
            title: actions.isPinned ? "取消置顶" : "置顶条目",
            symbol: actions.isPinned ? "star.slash" : "star",
            action: #selector(handleTogglePin)
        ))

        menu.addItem(.separator())

        menu.addItem(makeItem(title: "删除条目", symbol: "trash", action: #selector(handleDelete)))
        return menu
    }

    private func makeItem(title: String, symbol: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }

    @objc private func handlePasteOriginal() { contextActions?.onPasteOriginal() }
    @objc private func handlePastePlainText() { contextActions?.onPastePlainText() }
    @objc private func handleCopyOnly() { contextActions?.onCopyOnly() }
    @objc private func handleCopyOCR() { contextActions?.onCopyOCRText() }
    @objc private func handleBeginInlineEdit() { contextActions?.onBeginInlineEdit() }
    @objc private func handleOpenAliasEditor() { contextActions?.onOpenAliasEditor() }
    @objc private func handleOpenTagPicker() { contextActions?.onOpenTagPicker() }
    @objc private func handleTogglePin() { contextActions?.onTogglePin() }
    @objc private func handleDelete() { contextActions?.onDelete() }
}
