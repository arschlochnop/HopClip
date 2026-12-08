// SearchBarView.swift
// 顶部工具栏（方案 A+）：左侧搜索输入框（方案 B 轻底细描边槽）+ 右侧定位模式原生下拉按钮与固定窗口开关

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
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.secondary)

                PanelSearchTextField(
                    text: $viewModel.searchText,
                    placeholder: "搜索文本、截图 OCR 文字…",
                    isOccludedByOverlay: viewModel.activeOverlay != nil,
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

            // 弹窗定位模式按钮（方案 B 轻底细描边 + 原生 NSMenu）
            HopClipNativeMenuButton(
                entries: {
                    PanelPositionMode.allCases.map { mode in
                        NativeMenuEntry(
                            title: mode.displayName,
                            symbolName: mode.symbolName,
                            isChecked: viewModel.positionMode == mode
                        ) {
                            viewModel.setPositionMode(mode)
                        }
                    }
                },
                placement: .below,
                horizontalPadding: 10,
                verticalPadding: 6
            ) {
                HStack(spacing: 5) {
                    Image(systemName: viewModel.positionMode.symbolName)
                        .font(.system(size: 11))
                    Text(viewModel.positionMode.displayName)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .opacity(0.7)
                }
            }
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
                horizontalPadding: 10,
                verticalPadding: 6
            ))
            .fixedSize()
            .help(viewModel.isWindowPinned ? "已固定窗口：点击外部或粘贴不关闭（可拖动窗口）" : "固定窗口：保持浮置不自动关闭，方便连续粘贴")
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
    }
}

/// 可被浮层遮挡的搜索输入框（浮层弹出时释放字段编辑器并停止 I-Beam 光标穿透）
private final class OccludableSearchTextField: NSTextField {
    var isOccludedByOverlay: Bool = false {
        didSet {
            guard oldValue != isOccludedByOverlay else { return }
            if isOccludedByOverlay {
                if let editor = currentEditor(), window?.firstResponder === editor {
                    window?.makeFirstResponder(nil)
                }
                discardCursorRects()
                NSCursor.arrow.set()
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

/// 封装原生 NSTextField：确保在 non-activating NSPanel 内正常输入中文 IME，且可由 PanelController 精准聚焦
private struct PanelSearchTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let isOccludedByOverlay: Bool
    let onReady: (NSTextField) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> OccludableSearchTextField {
        let field = OccludableSearchTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        field.textColor = .labelColor
        field.placeholderString = placeholder
        field.lineBreakMode = .byTruncatingHead
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        field.stringValue = text
        field.isOccludedByOverlay = isOccludedByOverlay

        DispatchQueue.main.async {
            onReady(field)
        }
        return field
    }

    func updateNSView(_ nsView: OccludableSearchTextField, context: Context) {
        nsView.isOccludedByOverlay = isOccludedByOverlay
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
