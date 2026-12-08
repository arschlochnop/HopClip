// ShortcutNames.swift
// 全局快捷键定义（默认 ⌥⌘C，后续在设置窗口中支持用户自定义）

import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    /// 唤出 / 关闭剪贴板历史面板的全局快捷键（默认 ⌥⌘C）
    static let toggleHistoryPanel = Self(
        "toggleHistoryPanel",
        default: .init(.c, modifiers: [.option, .command])
    )
}
