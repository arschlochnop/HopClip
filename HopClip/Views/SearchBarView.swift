// SearchBarView.swift
// 顶部工具栏（方案 A+）：左侧搜索输入框（兼容 non-activating panel 与中文 IME）+ 右侧定位模式下拉与固定窗口按钮

import AppKit
import SwiftUI

/// 面板顶部搜索与窗口控制栏
struct SearchBarView: View {
    @ObservedObject var viewModel: PanelViewModel
    let onTextFieldReady: (NSTextField) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            // 搜索输入槽（方案 A+ 轻底细描边）
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)

                PanelSearchTextField(
                    text: $viewModel.searchText,
                    placeholder: "搜索文本、截图 OCR 文字…（也可点下方按钮筛选）",
                    onReady: onTextFieldReady
                )
                .frame(maxWidth: .infinity)

                if !viewModel.searchText.isEmpty {
                    Button {
                        viewModel.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("清空搜索")
                }

                if !viewModel.totalCountText.isEmpty {
                    Text(viewModel.totalCountText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize()
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(HopClipSurface.cardFill(for: colorScheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(HopClipSurface.softBorder(for: colorScheme), lineWidth: 1)
            )

            // 弹窗定位模式菜单（屏幕居中 / 跟随鼠标 / 跟随输入光标）
            Menu {
                ForEach(PanelPositionMode.allCases) { mode in
                    Button {
                        viewModel.setPositionMode(mode)
                    } label: {
                        HStack {
                            Image(systemName: mode.symbolName)
                            Text(mode.displayName)
                            if viewModel.positionMode == mode {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: viewModel.positionMode.symbolName)
                        .font(.system(size: 11))
                    Text(viewModel.positionMode.displayName)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .hopClipSoftChrome(horizontalPadding: 9, verticalPadding: 6)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("设置面板弹出位置（居中 / 跟随鼠标 / 跟随输入光标）")

            // 固定窗口模式开关（固定后失焦或粘贴不关闭，且可拖动位置）
            Button {
                viewModel.toggleWindowPinned()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: viewModel.isWindowPinned ? "pin.fill" : "pin")
                        .font(.system(size: 11))
                    Text(viewModel.isWindowPinned ? "已固定" : "固定")
                }
            }
            .buttonStyle(HopClipSoftButtonStyle(
                isActive: viewModel.isWindowPinned,
                horizontalPadding: 9,
                verticalPadding: 6
            ))
            .help(viewModel.isWindowPinned ? "已固定窗口：点击外部或粘贴不关闭（可拖动窗口）" : "固定窗口：保持浮置不自动关闭，方便连续粘贴")
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
    }
}

/// 封装原生 NSTextField：确保在 non-activating NSPanel 内正常输入中文 IME，且可由 PanelController 精准聚焦
private struct PanelSearchTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onReady: (NSTextField) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 14.5, weight: .regular)
        field.textColor = .labelColor
        field.placeholderString = placeholder
        field.lineBreakMode = .byTruncatingHead
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        field.stringValue = text

        DispatchQueue.main.async {
            onReady(field)
        }
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        @Binding var text: String

        init(text: Binding<String>) {
            _text = text
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if text != field.stringValue {
                text = field.stringValue
            }
        }

        // 防止 NSTextField 自行发出蜂鸣声（方向键与回车已由 PanelController 统一处理）
        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.moveUp(_:))
                || commandSelector == #selector(NSResponder.moveDown(_:))
                || commandSelector == #selector(NSResponder.insertNewline(_:))
                || commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                return true
            }
            return false
        }
    }
}
