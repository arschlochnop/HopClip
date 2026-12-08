// ClipListView.swift
// 左侧懒加载分页结果列表：原生 mouseDown 0ms 单击/双击 + NSTrackingArea(.activeAlways) 悬停自动切换（与键盘 ↑↓ 互不抢焦点）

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

/// 左侧结果列表视图（SPEC 3.3 / 4.4 / 4.6）
struct ClipListView: View {
    @ObservedObject var viewModel: PanelViewModel
    let onRowSingleClick: (ClipListItem) -> Void
    let onRowDoubleClick: (ClipListItem) -> Void

    var body: some View {
        Group {
            if viewModel.items.isEmpty && !viewModel.isLoadingPage {
                VStack {
                    Spacer()
                    Text(viewModel.emptyStateMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(viewModel.items.enumerated()), id: \.element.id) { index, item in
                                ClipRowView(
                                    item: item,
                                    rowIndex: index,
                                    isSelected: item.id == viewModel.selectedID,
                                    highlightKeywords: viewModel.activeQuery.keywords,
                                    thumbnailCache: viewModel.thumbnailCache
                                )
                                .equatable()
                                .overlay {
                                    // 原生事件捕获：悬停即切换选中 + mouseDown 0ms 单击/双击
                                    InstantRowInteractionCatcher(
                                        onHoverSelect: {
                                            viewModel.select(id: item.id, fromKeyboard: false)
                                        },
                                        onSingleClick: { onRowSingleClick(item) },
                                        onDoubleClick: { onRowDoubleClick(item) }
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
                    // 仅键盘 ↑/↓ 导航时自动滚动可见，鼠标悬停/点击不再触发多余滚动重排
                    .onChange(of: viewModel.keyboardScrollTrigger) { _, _ in
                        guard let targetID = viewModel.selectedID else { return }
                        withAnimation(.none) {
                            proxy.scrollTo(targetID)
                        }
                    }
                }
            }
        }
    }
}

/// 轻量 AppKit 交互捕获视图：
/// - 通过 NSTrackingArea(.activeAlways) 在 non-activating NSPanel 内可靠接收悬停与移动事件，光标移到条目上即自动切换预览；
/// - 通过 mouseDown 0ms 响应单击与双击，无 SwiftUI 双击超时延迟。
private struct InstantRowInteractionCatcher: NSViewRepresentable {
    let onHoverSelect: () -> Void
    let onSingleClick: () -> Void
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> RowInteractionNSView {
        let view = RowInteractionNSView()
        view.onHoverSelect = onHoverSelect
        view.onSingleClick = onSingleClick
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: RowInteractionNSView, context: Context) {
        nsView.onHoverSelect = onHoverSelect
        nsView.onSingleClick = onSingleClick
        nsView.onDoubleClick = onDoubleClick
    }
}

private final class RowInteractionNSView: NSView {
    var onHoverSelect: (() -> Void)?
    var onSingleClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        // 使用 .activeAlways 确保在 non-activating NSPanel（App 未激活状态）下仍能实时响应鼠标悬停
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
}
