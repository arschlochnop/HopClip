// HistoryPanelView.swift
// 方案 A+ 主面板容器（SPEC 7.2）：820×520 原生液态毛玻璃 + 14pt 连续圆角 + 方案 B 轻底细描边按钮体系
// 顶部搜索与定位/固定栏 + 第二行可视化筛选条 + 左侧结果列表 + 右侧预览与常驻操作条

import AppKit
import HopClipCore
import SwiftUI

// MARK: - 方案 A+ 共享视觉组件与方案 B 轻底细描边按钮样式

enum HopClipSurface {
    static func softFill(for scheme: ColorScheme, hovered: Bool = false) -> Color {
        if scheme == .dark {
            return Color.white.opacity(hovered ? 0.12 : 0.065)
        } else {
            return Color.white.opacity(hovered ? 0.96 : 0.78)
        }
    }

    static func softBorder(for scheme: ColorScheme, hovered: Bool = false) -> Color {
        if scheme == .dark {
            return Color.white.opacity(hovered ? 0.24 : 0.13)
        } else {
            return Color.black.opacity(hovered ? 0.22 : 0.11)
        }
    }

    static func cardFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.05) : Color.white.opacity(0.66)
    }

    static func subBarFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.035) : Color.black.opacity(0.025)
    }

    static func hairlineBorder(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.09)
    }
}

/// 方案 B 风格轻底细描边按钮（清晰边界 + 悬停微提亮，在毛玻璃底板上层次分明）
struct HopClipSoftButtonStyle: ButtonStyle {
    var isActive: Bool = false
    var accentTint: Color = .accentColor
    var isPill: Bool = false
    var horizontalPadding: CGFloat = 10
    var verticalPadding: CGFloat = 5

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        let radius: CGFloat = isPill ? 999 : 7
        let fill: Color = {
            if isActive {
                return accentTint.opacity(colorScheme == .dark ? 0.22 : 0.14)
            }
            return HopClipSurface.softFill(for: colorScheme, hovered: isHovered || configuration.isPressed)
        }()
        let stroke: Color = {
            if isActive {
                return accentTint.opacity(colorScheme == .dark ? 0.52 : 0.42)
            }
            return HopClipSurface.softBorder(for: colorScheme, hovered: isHovered || configuration.isPressed)
        }()

        configuration.label
            .font(.system(size: 12, weight: isActive ? .medium : .regular))
            .foregroundStyle(isActive ? accentTint : Color.primary)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(stroke, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .onHover { hovering in
                isHovered = hovering
            }
    }
}

/// 方案 B 轻底细描边容器修饰（供 SwiftUI Menu 标签复用，与普通按钮视觉完全一致）
struct HopClipSoftControlChrome: ViewModifier {
    var isActive: Bool = false
    var accentTint: Color = .accentColor
    var isPill: Bool = false
    var horizontalPadding: CGFloat = 10
    var verticalPadding: CGFloat = 5

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered: Bool = false

    func body(content: Content) -> some View {
        let radius: CGFloat = isPill ? 999 : 7
        let fill = isActive
            ? accentTint.opacity(colorScheme == .dark ? 0.22 : 0.14)
            : HopClipSurface.softFill(for: colorScheme, hovered: isHovered)
        let stroke = isActive
            ? accentTint.opacity(colorScheme == .dark ? 0.52 : 0.42)
            : HopClipSurface.softBorder(for: colorScheme, hovered: isHovered)

        content
            .font(.system(size: 12, weight: isActive ? .medium : .regular))
            .foregroundStyle(isActive ? accentTint : Color.primary)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(stroke, lineWidth: 1)
            )
            .onHover { hovering in
                isHovered = hovering
            }
    }
}

extension View {
    func hopClipSoftChrome(
        isActive: Bool = false,
        accentTint: Color = .accentColor,
        isPill: Bool = false,
        horizontalPadding: CGFloat = 10,
        verticalPadding: CGFloat = 5
    ) -> some View {
        modifier(HopClipSoftControlChrome(
            isActive: isActive,
            accentTint: accentTint,
            isPill: isPill,
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding
        ))
    }
}

// MARK: - 主面板视图

/// 剪贴板历史浮动面板主视图（方案 A+）
struct HistoryPanelView: View {
    @ObservedObject var viewModel: PanelViewModel
    let onSearchFieldReady: (NSTextField) -> Void
    let onRequestFocusSearchField: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    /// 左侧列表宽度（820pt × 41% ≈ 338pt）
    private let listPaneWidth: CGFloat = 338

    var body: some View {
        VStack(spacing: 0) {
            // ① 顶部搜索框 + 定位模式下拉 + 固定窗口按钮
            SearchBarView(
                viewModel: viewModel,
                onTextFieldReady: onSearchFieldReady
            )

            Rectangle()
                .fill(HopClipSurface.hairlineBorder(for: colorScheme))
                .frame(height: 1)

            // ② 第二行可视化筛选条（类型 / 置顶 / 时间 / 来源应用）
            FilterBarView(viewModel: viewModel)

            Rectangle()
                .fill(HopClipSurface.hairlineBorder(for: colorScheme))
                .frame(height: 1)

            // ③ 主体双栏：左侧结果列表 + 右侧预览与操作栏
            HStack(spacing: 0) {
                ClipListView(
                    viewModel: viewModel,
                    onRowSingleClick: { item in
                        viewModel.select(id: item.id)
                        onRequestFocusSearchField()
                    },
                    onRowDoubleClick: { item in
                        viewModel.select(id: item.id)
                        viewModel.pasteItem(id: item.id, asPlainText: false)
                    }
                )
                .frame(width: listPaneWidth)

                Rectangle()
                    .fill(HopClipSurface.hairlineBorder(for: colorScheme))
                    .frame(width: 1)

                PreviewPaneView(
                    previewStore: viewModel.previewStore,
                    onPasteOriginal: { id in viewModel.pasteItem(id: id, asPlainText: false) },
                    onPastePlainText: { id in viewModel.pasteItem(id: id, asPlainText: true) },
                    onCopyOnly: { id in viewModel.copyItemOnly(id: id) },
                    onCopyOCRText: { id in viewModel.copyOCRText(for: id) },
                    onTogglePin: { id in viewModel.togglePin(id: id) },
                    onDelete: { id in viewModel.deleteItem(id: id) }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: FloatingPanel.panelSize.width, height: FloatingPanel.panelSize.height)
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12),
                    lineWidth: 1
                )
        )
    }
}

// MARK: - 第二行可视化筛选条

private struct FilterBarView: View {
    @ObservedObject var viewModel: PanelViewModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 6) {
            // 类型筛选胶囊
            Button("全部") {
                viewModel.setTypeFilter(nil)
            }
            .buttonStyle(HopClipSoftButtonStyle(isActive: viewModel.selectedTypeFilter == nil, isPill: true, horizontalPadding: 9, verticalPadding: 4))

            Button("文本") {
                viewModel.setTypeFilter(.text)
            }
            .buttonStyle(HopClipSoftButtonStyle(isActive: viewModel.selectedTypeFilter == .text, isPill: true, horizontalPadding: 9, verticalPadding: 4))

            Button("图片(OCR)") {
                viewModel.setTypeFilter(.image)
            }
            .buttonStyle(HopClipSoftButtonStyle(isActive: viewModel.selectedTypeFilter == .image, isPill: true, horizontalPadding: 9, verticalPadding: 4))

            Button("文件") {
                viewModel.setTypeFilter(.file)
            }
            .buttonStyle(HopClipSoftButtonStyle(isActive: viewModel.selectedTypeFilter == .file, isPill: true, horizontalPadding: 9, verticalPadding: 4))

            Button {
                viewModel.togglePinnedFilter()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: viewModel.pinnedFilterOnly ? "star.fill" : "star")
                        .font(.system(size: 10.5))
                    Text("置顶")
                }
            }
            .buttonStyle(HopClipSoftButtonStyle(
                isActive: viewModel.pinnedFilterOnly,
                accentTint: .orange,
                isPill: true,
                horizontalPadding: 9,
                verticalPadding: 4
            ))

            Rectangle()
                .fill(HopClipSurface.hairlineBorder(for: colorScheme))
                .frame(width: 1, height: 14)
                .padding(.horizontal, 2)

            // 时间范围下拉菜单
            Menu {
                Button {
                    viewModel.setTimePreset(nil)
                } label: {
                    menuCheckRow("全部时间", checked: viewModel.selectedTimePreset == nil)
                }
                Divider()
                ForEach(TimeRangePreset.allCases) { preset in
                    Button {
                        viewModel.setTimePreset(preset)
                    } label: {
                        menuCheckRow(preset.displayName, checked: viewModel.selectedTimePreset == preset)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "clock")
                        .font(.system(size: 10.5))
                    Text(viewModel.selectedTimePreset.map { "时间: \($0.displayName)" } ?? "时间")
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .hopClipSoftChrome(
                    isActive: viewModel.selectedTimePreset != nil,
                    isPill: true,
                    horizontalPadding: 9,
                    verticalPadding: 4
                )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()

            // 来源应用下拉菜单
            Menu {
                Button {
                    viewModel.setAppSource(nil)
                } label: {
                    menuCheckRow("全部应用", checked: viewModel.selectedAppSource == nil)
                }
                if !viewModel.availableAppSources.isEmpty {
                    Divider()
                    ForEach(viewModel.availableAppSources, id: \.bundleID) { source in
                        Button {
                            viewModel.setAppSource(source)
                        } label: {
                            menuCheckRow(source.appName, checked: viewModel.selectedAppSource?.bundleID == source.bundleID)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "app.dashed")
                        .font(.system(size: 10.5))
                    Text(viewModel.selectedAppSource.map { "应用: \($0.appName)" } ?? "应用")
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .hopClipSoftChrome(
                    isActive: viewModel.selectedAppSource != nil,
                    isPill: true,
                    horizontalPadding: 9,
                    verticalPadding: 4
                )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()

            Spacer(minLength: 4)

            if viewModel.hasActiveFilters {
                Button("重置") {
                    viewModel.resetAllFilters()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(HopClipSurface.subBarFill(for: colorScheme))
    }

    private func menuCheckRow(_ title: String, checked: Bool) -> some View {
        HStack {
            Text(title)
            if checked {
                Image(systemName: "checkmark")
            }
        }
    }
}
