// HistoryPanelView.swift
// 方案 A+ 主面板容器（SPEC 7.2）：820×520 原生液态毛玻璃 + 深邃染色层 + 方案 B 轻底细描边按钮体系
// 提供通用 NativeMenuButton（避免 SwiftUI Menu 在 macOS 吞掉背景/描边/箭头颜色）

import AppKit
import HopClipCore
import SwiftUI

// MARK: - 方案 A+ 视觉 Token 与品牌色（严格对齐定稿设计稿）

extension Color {
    /// 解析 #RRGGBB 十六进制颜色（用于自定义标签圆点）
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        var rgb: UInt64 = 0
        if Scanner(string: cleaned).scanHexInt64(&rgb), cleaned.count == 6 {
            let r = Double((rgb & 0xFF0000) >> 16) / 255.0
            let g = Double((rgb & 0x00FF00) >> 8) / 255.0
            let b = Double(rgb & 0x0000FF) / 255.0
            self.init(red: r, green: g, blue: b)
        } else {
            self.init(red: 0.22, green: 0.74, blue: 0.97)
        }
    }
}

enum HopClipSurface {
    /// 品牌电光蓝渐变（主粘贴按钮、当前激活类型胶囊）
    static let brandBlueGradient = LinearGradient(
        colors: [
            Color(red: 0.231, green: 0.510, blue: 0.965), // #3B82F6
            Color(red: 0.145, green: 0.388, blue: 0.922)  // #2563EB
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    static let brandBlue = Color(red: 0.231, green: 0.510, blue: 0.965)
    static let brandBlueTextDark = Color(red: 0.576, green: 0.773, blue: 0.992) // #93C5FD
    static let brandBlueTextLight = Color(red: 0.145, green: 0.388, blue: 0.922)
    static let pinAmber = Color(red: 0.961, green: 0.620, blue: 0.043)         // #F59E0B

    /// 叠加在 NSVisualEffectView(.hudWindow) 上的染色层，避免透出杂乱壁纸/深浅窗口变灰泥色
    static func panelTint(for scheme: ColorScheme) -> Color {
        if scheme == .dark {
            return Color(red: 0.106, green: 0.122, blue: 0.157).opacity(0.82) // ~rgba(27, 31, 40, 0.82)
        } else {
            return Color(red: 0.980, green: 0.984, blue: 0.992).opacity(0.86) // ~rgba(250, 251, 253, 0.86)
        }
    }

    /// 方案 B 按钮轻底色
    static func softFill(for scheme: ColorScheme, hovered: Bool = false) -> Color {
        if scheme == .dark {
            return Color.white.opacity(hovered ? 0.125 : 0.068)
        } else {
            return Color.white.opacity(hovered ? 0.98 : 0.82)
        }
    }

    /// 方案 B 按钮 1px 细描边
    static func softBorder(for scheme: ColorScheme, hovered: Bool = false) -> Color {
        if scheme == .dark {
            return Color.white.opacity(hovered ? 0.25 : 0.14)
        } else {
            return Color.black.opacity(hovered ? 0.22 : 0.12)
        }
    }

    /// 搜索槽与正文卡片衬底
    static func cardFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.055) : Color.white.opacity(0.76)
    }

    /// 筛选条与底部栏微弱底色
    static func subBarFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.035) : Color.black.opacity(0.03)
    }

    /// 细分割线
    static func hairlineBorder(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.09)
    }

    /// 选中行柔和电光蓝底与描边
    static func selectedRowFill(for scheme: ColorScheme) -> Color {
        brandBlue.opacity(scheme == .dark ? 0.22 : 0.13)
    }

    static func selectedRowBorder(for scheme: ColorScheme) -> Color {
        brandBlue.opacity(scheme == .dark ? 0.48 : 0.36)
    }
}

/// 方案 B 风格轻底细描边按钮（支持 3 态：普通轻底细描边 / 柔和激活态 / 品牌蓝实心胶囊态）
struct HopClipSoftButtonStyle: ButtonStyle {
    var isSolidPrimary: Bool = false
    var isActive: Bool = false
    var accentTint: Color = HopClipSurface.brandBlue
    var isPill: Bool = false
    var horizontalPadding: CGFloat = 10
    var verticalPadding: CGFloat = 5

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        let radius: CGFloat = isPill ? 999 : 7
        let activeTextColor: Color = {
            if isSolidPrimary { return .white }
            if isActive {
                if accentTint == HopClipSurface.brandBlue {
                    return colorScheme == .dark ? HopClipSurface.brandBlueTextDark : HopClipSurface.brandBlueTextLight
                }
                return accentTint
            }
            return colorScheme == .dark ? Color.white.opacity(0.92) : Color.primary
        }()

        let borderColor: Color = {
            if isSolidPrimary { return Color.white.opacity(0.20) }
            if isActive { return accentTint.opacity(colorScheme == .dark ? 0.50 : 0.42) }
            return HopClipSurface.softBorder(for: colorScheme, hovered: isHovered || configuration.isPressed)
        }()

        configuration.label
            .font(.system(size: 12, weight: (isSolidPrimary || isActive) ? .medium : .regular))
            .foregroundStyle(activeTextColor)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background {
                if isSolidPrimary {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(HopClipSurface.brandBlueGradient)
                } else if isActive {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(accentTint.opacity(colorScheme == .dark ? 0.22 : 0.14))
                } else {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(HopClipSurface.softFill(for: colorScheme, hovered: isHovered || configuration.isPressed))
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.86 : 1.0)
            .onHover { hovering in
                isHovered = hovering
            }
    }
}

// MARK: - 原生 NSMenu 锚点按钮（彻底解决 SwiftUI Menu 吞掉背景、描边和箭头颜色的问题）

struct NativeMenuEntry {
    let title: String
    let symbolName: String?
    let isChecked: Bool
    let isSeparator: Bool
    let action: (() -> Void)?

    init(title: String, symbolName: String? = nil, isChecked: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbolName = symbolName
        self.isChecked = isChecked
        self.isSeparator = false
        self.action = action
    }

    private init(separator: Bool) {
        self.title = ""
        self.symbolName = nil
        self.isChecked = false
        self.isSeparator = separator
        self.action = nil
    }

    static var separator: NativeMenuEntry { NativeMenuEntry(separator: true) }
}

enum NativeMenuPlacement {
    case below
    case above
}

/// 用任意自定义 SwiftUI 视觉标签承接点击，并原地弹出原生 macOS NSMenu（0ms 响应、样式 100% 精准）
struct HopClipNativeMenuButton<Label: View>: View {
    let entries: () -> [NativeMenuEntry]
    var placement: NativeMenuPlacement = .below
    var isSoftButton: Bool = true
    var isActive: Bool = false
    var accentTint: Color = HopClipSurface.brandBlue
    var isPill: Bool = false
    var horizontalPadding: CGFloat = 10
    var verticalPadding: CGFloat = 5
    @ViewBuilder let label: () -> Label

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered: Bool = false

    var body: some View {
        Group {
            if isSoftButton {
                let radius: CGFloat = isPill ? 999 : 7
                let textColor: Color = {
                    if isActive {
                        return colorScheme == .dark ? HopClipSurface.brandBlueTextDark : HopClipSurface.brandBlueTextLight
                    }
                    return colorScheme == .dark ? Color.white.opacity(0.92) : Color.primary
                }()
                let fill = isActive
                    ? accentTint.opacity(colorScheme == .dark ? 0.22 : 0.14)
                    : HopClipSurface.softFill(for: colorScheme, hovered: isHovered)
                let stroke = isActive
                    ? accentTint.opacity(colorScheme == .dark ? 0.50 : 0.42)
                    : HopClipSurface.softBorder(for: colorScheme, hovered: isHovered)

                label()
                    .font(.system(size: 12, weight: isActive ? .medium : .regular))
                    .foregroundStyle(textColor)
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
            } else {
                label()
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .overlay {
            NativeMenuClickOverlay(entries: entries, placement: placement)
        }
    }
}

private struct NativeMenuClickOverlay: NSViewRepresentable {
    let entries: () -> [NativeMenuEntry]
    let placement: NativeMenuPlacement

    func makeNSView(context: Context) -> NativeMenuTriggerNSView {
        let view = NativeMenuTriggerNSView()
        view.entriesProvider = entries
        view.placement = placement
        return view
    }

    func updateNSView(_ nsView: NativeMenuTriggerNSView, context: Context) {
        nsView.entriesProvider = entries
        nsView.placement = placement
    }
}

private final class NativeMenuTriggerNSView: NSView {
    var entriesProvider: (() -> [NativeMenuEntry])?
    var placement: NativeMenuPlacement = .below
    private var retainedActions: [() -> Void] = []

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let entries = entriesProvider?(), !entries.isEmpty else { return }
        retainedActions.removeAll()

        let menu = NSMenu()
        menu.autoenablesItems = false
        for entry in entries {
            if entry.isSeparator {
                menu.addItem(.separator())
                continue
            }
            let item = NSMenuItem(title: entry.title, action: #selector(handleMenuItem(_:)), keyEquivalent: "")
            item.target = self
            item.state = entry.isChecked ? .on : .off
            if let symbol = entry.symbolName {
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            }
            if let action = entry.action {
                item.tag = retainedActions.count
                retainedActions.append(action)
            } else {
                item.tag = -1
                item.isEnabled = false
            }
            menu.addItem(item)
        }

        let anchorPoint: NSPoint
        switch placement {
        case .below:
            anchorPoint = NSPoint(x: 0, y: -4)
        case .above:
            anchorPoint = NSPoint(x: 0, y: bounds.height + 4)
        }
        menu.popUp(positioning: nil, at: anchorPoint, in: self)
    }

    @objc private func handleMenuItem(_ sender: NSMenuItem) {
        let index = sender.tag
        guard index >= 0, index < retainedActions.count else { return }
        retainedActions[index]()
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
                    tags: viewModel.selectedID.map { viewModel.tags(for: $0) } ?? [],
                    inlineEditMode: viewModel.inlineEditMode,
                    inlineEditDraft: $viewModel.inlineEditDraft,
                    isOccludedByOverlay: viewModel.activeOverlay != nil,
                    onPasteOriginal: { id in viewModel.pasteItem(id: id, asPlainText: false) },
                    onPastePlainText: { id in viewModel.pasteItem(id: id, asPlainText: true) },
                    onCopyOnly: { id in viewModel.copyItemOnly(id: id) },
                    onCopyOCRText: { id in viewModel.copyOCRText(for: id) },
                    onTogglePin: { id in viewModel.togglePin(id: id) },
                    onDelete: { id in viewModel.deleteItem(id: id) },
                    onOpenTagPicker: { id in viewModel.openTagPicker(for: id) },
                    onOpenAliasEditor: { id in viewModel.openAliasEditor(for: id) },
                    onBeginInlineEdit: { id in viewModel.beginInlineEdit(for: id) },
                    onCancelInlineEdit: {
                        viewModel.cancelInlineEdit()
                        onRequestFocusSearchField()
                    },
                    onSaveInlineEdit: { andPaste in
                        viewModel.saveInlineEdit(andPaste: andPaste)
                        onRequestFocusSearchField()
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: FloatingPanel.panelSize.width, height: FloatingPanel.panelSize.height)
        .allowsHitTesting(viewModel.activeOverlay == nil)
        .background(HopClipSurface.panelTint(for: colorScheme))
        .overlay {
            if let overlay = viewModel.activeOverlay {
                ZStack {
                    Color.black.opacity(colorScheme == .dark ? 0.36 : 0.18)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            viewModel.closeOverlay()
                            onRequestFocusSearchField()
                        }

                    switch overlay {
                    case .tagPicker(let clipID):
                        TagPickerOverlay(
                            viewModel: viewModel,
                            clipID: clipID,
                            onClose: {
                                viewModel.closeOverlay()
                                onRequestFocusSearchField()
                            }
                        )
                    case .aliasEditor(let clipID):
                        AliasEditorOverlay(
                            viewModel: viewModel,
                            clipID: clipID,
                            onClose: {
                                viewModel.closeOverlay()
                                onRequestFocusSearchField()
                            }
                        )
                    }

                    // 置于浮层最顶层（hitTest 返回 nil 不拦截点击），使用 .activeAlways 跟踪区在非激活面板内精确控制箭头 / 输入光标
                    OverlayArrowCursorView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.15) : Color.black.opacity(0.12),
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
            // 类型筛选胶囊（当前选中态用品牌蓝实心胶囊，未选中用方案 B 轻底细描边）
            Button("全部") {
                viewModel.setTypeFilter(nil)
            }
            .buttonStyle(HopClipSoftButtonStyle(
                isSolidPrimary: viewModel.selectedTypeFilter == nil,
                isPill: true,
                horizontalPadding: 10,
                verticalPadding: 4
            ))

            Button("文本") {
                viewModel.setTypeFilter(.text)
            }
            .buttonStyle(HopClipSoftButtonStyle(
                isSolidPrimary: viewModel.selectedTypeFilter == .text,
                isPill: true,
                horizontalPadding: 10,
                verticalPadding: 4
            ))

            Button("图片 (OCR)") {
                viewModel.setTypeFilter(.image)
            }
            .buttonStyle(HopClipSoftButtonStyle(
                isSolidPrimary: viewModel.selectedTypeFilter == .image,
                isPill: true,
                horizontalPadding: 10,
                verticalPadding: 4
            ))

            Button("文件") {
                viewModel.setTypeFilter(.file)
            }
            .buttonStyle(HopClipSoftButtonStyle(
                isSolidPrimary: viewModel.selectedTypeFilter == .file,
                isPill: true,
                horizontalPadding: 10,
                verticalPadding: 4
            ))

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
                accentTint: HopClipSurface.pinAmber,
                isPill: true,
                horizontalPadding: 10,
                verticalPadding: 4
            ))

            Rectangle()
                .fill(HopClipSurface.hairlineBorder(for: colorScheme))
                .frame(width: 1, height: 14)
                .padding(.horizontal, 2)

            // 时间范围下拉（方案 B 轻底细描边 + 原生 NSMenu）
            HopClipNativeMenuButton(
                entries: {
                    var list: [NativeMenuEntry] = [
                        NativeMenuEntry(title: "全部时间", isChecked: viewModel.selectedTimePreset == nil) {
                            viewModel.setTimePreset(nil)
                        },
                        .separator
                    ]
                    for preset in TimeRangePreset.allCases {
                        list.append(NativeMenuEntry(
                            title: preset.displayName,
                            isChecked: viewModel.selectedTimePreset == preset
                        ) {
                            viewModel.setTimePreset(preset)
                        })
                    }
                    return list
                },
                placement: .below,
                isActive: viewModel.selectedTimePreset != nil,
                isPill: true,
                horizontalPadding: 10,
                verticalPadding: 4
            ) {
                HStack(spacing: 4) {
                    Text(viewModel.selectedTimePreset.map { "时间: \($0.displayName)" } ?? "时间: 全部")
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .opacity(0.7)
                }
            }
            .fixedSize()

            // 来源应用下拉（方案 B 轻底细描边 + 原生 NSMenu）
            HopClipNativeMenuButton(
                entries: {
                    var list: [NativeMenuEntry] = [
                        NativeMenuEntry(title: "全部应用", isChecked: viewModel.selectedAppSource == nil) {
                            viewModel.setAppSource(nil)
                        }
                    ]
                    if !viewModel.availableAppSources.isEmpty {
                        list.append(.separator)
                        for source in viewModel.availableAppSources {
                            list.append(NativeMenuEntry(
                                title: source.appName,
                                isChecked: viewModel.selectedAppSource?.bundleID == source.bundleID
                            ) {
                                viewModel.setAppSource(source)
                            })
                        }
                    }
                    return list
                },
                placement: .below,
                isActive: viewModel.selectedAppSource != nil,
                isPill: true,
                horizontalPadding: 10,
                verticalPadding: 4
            ) {
                HStack(spacing: 4) {
                    Text(viewModel.selectedAppSource.map { "应用: \($0.appName)" } ?? "应用: 全部")
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .opacity(0.7)
                }
            }
            .fixedSize()

            // 自定义标签下拉（方案 B 轻底细描边 + 原生 NSMenu）
            HopClipNativeMenuButton(
                entries: {
                    var list: [NativeMenuEntry] = [
                        NativeMenuEntry(title: "全部标签", isChecked: viewModel.selectedTagFilter == nil) {
                            viewModel.setTagFilter(nil)
                        }
                    ]
                    if !viewModel.availableTags.isEmpty {
                        list.append(.separator)
                        for tag in viewModel.availableTags {
                            list.append(NativeMenuEntry(
                                title: tag.name,
                                symbolName: "tag.fill",
                                isChecked: viewModel.selectedTagFilter?.id == tag.id
                            ) {
                                viewModel.setTagFilter(tag)
                            })
                        }
                    }
                    return list
                },
                placement: .below,
                isActive: viewModel.selectedTagFilter != nil,
                isPill: true,
                horizontalPadding: 10,
                verticalPadding: 4
            ) {
                HStack(spacing: 4) {
                    if let selectedTag = viewModel.selectedTagFilter {
                        Circle()
                            .fill(Color(hex: selectedTag.colorHex))
                            .frame(width: 6, height: 6)
                        Text("标签: \(selectedTag.name)")
                            .lineLimit(1)
                    } else {
                        Text("标签: 全部")
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .opacity(0.7)
                }
            }
            .fixedSize()

            Spacer(minLength: 4)

            if viewModel.hasActiveFilters {
                Button("重置") {
                    viewModel.resetAllFilters()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(colorScheme == .dark ? HopClipSurface.brandBlueTextDark : HopClipSurface.brandBlueTextLight)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(HopClipSurface.subBarFill(for: colorScheme))
    }
}

// MARK: - 浮层默认箭头光标重置层（在 .nonactivatingPanel 内使用 .activeAlways 追踪区精准区分输入框与按钮区域）

private struct OverlayArrowCursorView: NSViewRepresentable {
    func makeNSView(context: Context) -> ArrowCursorNSView {
        ArrowCursorNSView()
    }

    func updateNSView(_ nsView: ArrowCursorNSView, context: Context) {
        nsView.refreshCursorNow()
    }

    final class ArrowCursorNSView: NSView {
        private var trackingArea: NSTrackingArea?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                DispatchQueue.main.async { [weak self] in
                    self?.refreshCursorNow()
                }
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = trackingArea {
                removeTrackingArea(existing)
            }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            refreshCursorNow()
        }

        override func mouseMoved(with event: NSEvent) {
            refreshCursorNow()
        }

        override func cursorUpdate(with event: NSEvent) {
            refreshCursorNow()
        }

        func refreshCursorNow() {
            guard let window, let contentView = window.contentView else {
                NSCursor.arrow.set()
                return
            }
            let windowPoint = window.mouseLocationOutsideOfEventStream
            let contentPoint = contentView.convert(windowPoint, from: nil)
            guard contentView.bounds.contains(contentPoint) else {
                return
            }
            let hitView = contentView.hitTest(windowPoint)
            if isEditableTextInput(hitView) {
                NSCursor.iBeam.set()
            } else {
                NSCursor.arrow.set()
            }
        }

        private func isEditableTextInput(_ view: NSView?) -> Bool {
            var current = view
            var depth = 0
            while let v = current, depth < 4 {
                if let tv = v as? NSTextView, tv.isEditable {
                    return true
                }
                if let tf = v as? NSTextField, tf.isEditable {
                    return true
                }
                current = v.superview
                depth += 1
            }
            return false
        }

        // 绝不拦截鼠标点击，让所有点击事件完整透传给 SwiftUI 遮罩与浮层按钮
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}

/// 浮层右上角关闭按钮（带舒适点击热区与悬停反馈）
private struct OverlayCloseButton: View {
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isHovered ? .primary : .secondary)
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(isHovered ? HopClipSurface.softFill(for: colorScheme, hovered: true) : Color.clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("关闭 (Esc)")
    }
}

// MARK: - 面板内标签选择与新建浮层（v0.3.0）

private struct TagPickerOverlay: View {
    @ObservedObject var viewModel: PanelViewModel
    let clipID: Int64
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var newTagName: String = ""
    @State private var selectedColorHex: String = ClipTag.presetColors[0]

    var body: some View {
        let assignedIDs = Set(viewModel.tags(for: clipID).map(\.id))

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("管理条目标签", systemImage: "tag")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                OverlayCloseButton(action: onClose)
            }

            if viewModel.availableTags.isEmpty {
                Text("暂无标签，可在下方直接新建")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ScrollView(.vertical) {
                    VStack(spacing: 4) {
                        ForEach(viewModel.availableTags) { tag in
                            let isAssigned = assignedIDs.contains(tag.id)
                            Button {
                                viewModel.toggleTag(tag, on: clipID)
                            } label: {
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(Color(hex: tag.colorHex))
                                        .frame(width: 8, height: 8)
                                    Text(tag.name)
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: isAssigned ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 13))
                                        .foregroundStyle(isAssigned ? HopClipSurface.brandBlue : Color.secondary.opacity(0.5))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(isAssigned ? HopClipSurface.selectedRowFill(for: colorScheme) : HopClipSurface.softFill(for: colorScheme))
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .frame(maxHeight: 160)
            }

            Rectangle()
                .fill(HopClipSurface.hairlineBorder(for: colorScheme))
                .frame(height: 1)

            // 快速新建标签
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    TextField("输入新标签名…", text: $newTagName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(HopClipSurface.cardFill(for: colorScheme))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(HopClipSurface.softBorder(for: colorScheme), lineWidth: 1)
                        )
                        .onSubmit {
                            submitNewTag()
                        }

                    Button("添加") {
                        submitNewTag()
                    }
                    .buttonStyle(HopClipSoftButtonStyle(isSolidPrimary: true, horizontalPadding: 11, verticalPadding: 6))
                    .disabled(newTagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                HStack(spacing: 8) {
                    Text("颜色")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    ForEach(ClipTag.presetColors, id: \.self) { hex in
                        Button {
                            selectedColorHex = hex
                        } label: {
                            Circle()
                                .fill(Color(hex: hex))
                                .frame(width: 14, height: 14)
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.white, lineWidth: selectedColorHex == hex ? 2 : 0)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 300)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(colorScheme == .dark ? Color(red: 0.13, green: 0.15, blue: 0.19) : Color(nsColor: .windowBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(HopClipSurface.softBorder(for: colorScheme, hovered: true), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.38), radius: 22, y: 10)
    }

    private func submitNewTag() {
        let trimmed = newTagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        viewModel.createAndAssignTag(name: trimmed, colorHex: selectedColorHex, to: clipID)
        newTagName = ""
    }
}

// MARK: - 面板内别名与可选专属热键浮层（v0.3.0）

private struct AliasEditorOverlay: View {
    @ObservedObject var viewModel: PanelViewModel
    let clipID: Int64
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var aliasText: String = ""
    @State private var shortcutText: String = ""
    @State private var loaded: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("设置别名与专属热键", systemImage: "tag.circle")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                OverlayCloseButton(action: onClose)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("自定义别名 / 备注（可直接搜索命中）")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                TextField("例如：生产日志命令、公司地址…", text: $aliasText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(HopClipSurface.cardFill(for: colorScheme))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(HopClipSurface.softBorder(for: colorScheme), lineWidth: 1)
                    )
                    .onSubmit { save() }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("可选专属单键（设置后自动置顶，面板内按 ⌥+该键 一键粘贴）")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Text("⌥ +")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(HopClipSurface.subBarFill(for: colorScheme))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(HopClipSurface.softBorder(for: colorScheme), lineWidth: 1)
                        )

                    TextField("留空不绑定", text: $shortcutText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, design: .monospaced))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .frame(width: 110)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(HopClipSurface.cardFill(for: colorScheme))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(HopClipSurface.softBorder(for: colorScheme), lineWidth: 1)
                        )
                        .onChange(of: shortcutText) { _, newValue in
                            let filtered = newValue.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
                            let normalized = String(filtered.prefix(1)).uppercased()
                            if shortcutText != normalized {
                                shortcutText = normalized
                            }
                        }
                        .onSubmit { save() }

                    if !shortcutText.isEmpty {
                        Button("清除键位") {
                            shortcutText = ""
                        }
                        .buttonStyle(HopClipSoftButtonStyle(horizontalPadding: 8, verticalPadding: 5))
                    }
                }
            }

            HStack {
                Spacer()
                Button("取消", action: onClose)
                    .buttonStyle(HopClipSoftButtonStyle(horizontalPadding: 12, verticalPadding: 6))
                Button("保存") {
                    save()
                }
                .buttonStyle(HopClipSoftButtonStyle(isSolidPrimary: true, horizontalPadding: 14, verticalPadding: 6))
            }
            .padding(.top, 2)
        }
        .padding(16)
        .frame(width: 340)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(colorScheme == .dark ? Color(red: 0.13, green: 0.15, blue: 0.19) : Color(nsColor: .windowBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(HopClipSurface.softBorder(for: colorScheme, hovered: true), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.38), radius: 22, y: 10)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let item = viewModel.items.first(where: { $0.id == clipID }) {
                aliasText = item.title ?? ""
                shortcutText = item.pinShortcut ?? ""
            } else if let detail = viewModel.previewStore.snapshot?.detail, detail.id == clipID {
                aliasText = detail.title ?? ""
                shortcutText = detail.pinShortcut ?? ""
            }
        }
    }

    private func save() {
        viewModel.saveAliasAndShortcut(for: clipID, title: aliasText, shortcut: shortcutText)
        onClose()
    }
}
