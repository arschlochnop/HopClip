// HistoryPanelView.swift
// 历史面板主容器（SPEC 4.2 ~ 4.6）：顶部 52pt 搜索框 + 1pt 分隔线 + 左侧 42% 结果列表 + 右侧 58% 预览区，无底部常驻快捷键栏

import AppKit
import HopClipCore
import SwiftUI

/// 剪贴板历史浮动面板主视图
struct HistoryPanelView: View {
    @ObservedObject var viewModel: PanelViewModel
    let onSearchFieldReady: (NSTextField) -> Void
    let onRequestFocusSearchField: () -> Void

    /// 左侧列表宽度（760pt × 42% ≈ 319pt，按 SPEC 4.4）
    private let listPaneWidth: CGFloat = 319

    var body: some View {
        VStack(spacing: 0) {
            SearchBarView(
                text: $viewModel.searchText,
                totalCountText: viewModel.totalCountText,
                onTextFieldReady: onSearchFieldReady
            )

            Divider()

            HStack(spacing: 0) {
                ClipListView(
                    viewModel: viewModel,
                    onRowSingleClick: { item in
                        viewModel.select(id: item.id)
                        onRequestFocusSearchField()
                    },
                    onRowDoubleClick: { item in
                        viewModel.select(id: item.id)
                        viewModel.performPrimaryActionOnSelected(asPlainText: false)
                    }
                )
                .frame(width: listPaneWidth)

                Divider()

                PreviewPaneView(previewStore: viewModel.previewStore)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: FloatingPanel.panelSize.width, height: FloatingPanel.panelSize.height)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
    }
}
