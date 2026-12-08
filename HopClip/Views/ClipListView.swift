// ClipListView.swift
// 左侧懒加载分页结果列表：使用原生 mouseDown 0ms 即时响应单击/双击（消除 SwiftUI 双击手势的 400ms 延迟）

import AppKit
import HopClipCore
import SwiftUI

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
                                    // 原生 mouseDown 立即响应单击（0ms 零延迟），clickCount >= 2 触发双击粘贴
                                    InstantRowClickCatcher(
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
                    // 仅键盘 ↑/↓ 导航时自动滚动可见，鼠标点击已可见行不再触发多余滚动重排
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

/// 轻量 AppKit 点击捕获视图：在 mouseDown 瞬间响应选中，彻底消除 SwiftUI onTapGesture(count: 2) 导致的 ~400ms 单击延迟
private struct InstantRowClickCatcher: NSViewRepresentable {
    let onSingleClick: () -> Void
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> ClickCatcherNSView {
        let view = ClickCatcherNSView()
        view.onSingleClick = onSingleClick
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: ClickCatcherNSView, context: Context) {
        nsView.onSingleClick = onSingleClick
        nsView.onDoubleClick = onDoubleClick
    }
}

private final class ClickCatcherNSView: NSView {
    var onSingleClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 {
            onDoubleClick?()
        } else {
            onSingleClick?()
        }
    }
}
