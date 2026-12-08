// SearchBarView.swift
// 顶部搜索框：高 52pt，22pt 无边框 NSTextField（兼容 non-activating panel 与中文 IME），右侧小字显示异步结果总数

import AppKit
import SwiftUI

/// 面板顶部搜索栏（SPEC 4.3）
struct SearchBarView: View {
    @Binding var text: String
    let totalCountText: String
    let onTextFieldReady: (NSTextField) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(.secondary)

            PanelSearchTextField(
                text: $text,
                placeholder: "搜索剪贴板历史…",
                onReady: onTextFieldReady
            )
            .frame(maxWidth: .infinity)

            if !totalCountText.isEmpty {
                Text(totalCountText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize()
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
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
        field.font = NSFont.systemFont(ofSize: 22, weight: .regular)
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
