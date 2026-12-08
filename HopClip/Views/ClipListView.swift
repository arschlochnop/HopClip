// ClipListView.swift
// 左侧懒加载分页结果列表（每页 50 条，滚动到底触发下一页 Keyset 加载，键盘移动时自动滚动可见）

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
                                .id(item.id)
                                .onAppear {
                                    viewModel.loadNextPageIfNeeded(currentItem: item)
                                }
                                .onTapGesture(count: 2) {
                                    onRowDoubleClick(item)
                                }
                                .onTapGesture(count: 1) {
                                    onRowSingleClick(item)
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
                    .onChange(of: viewModel.selectedID) { _, newID in
                        guard let newID else { return }
                        withAnimation(.none) {
                            proxy.scrollTo(newID)
                        }
                    }
                }
            }
        }
    }
}
