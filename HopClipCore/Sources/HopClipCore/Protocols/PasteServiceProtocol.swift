// PasteServiceProtocol.swift
// PasteService 与辅助功能权限、按键合成协议定义（便于解耦与单元测试）

import Foundation

/// 粘贴/复制执行结果
public enum PasteOutcome: Equatable, Sendable {
    /// 已写回剪贴板并通过 CGEvent 模拟 ⌘V 粘贴到前台应用
    case pasted
    /// 未授予辅助功能权限，已降级为仅复制到剪贴板（由 UI 弹出轻量提示）
    case copiedWithoutAccessibilityPermission
    /// 仅复制到剪贴板（对应 ⌘C）
    case copiedOnly
}

/// 辅助功能权限检测与系统设置跳转协议
public protocol AccessibilityChecking: Sendable {
    /// 当前进程是否已获得辅助功能（Accessibility）权限
    var isTrusted: Bool { get }

    /// 向系统请求辅助功能权限弹窗（将应用注册到系统设置辅助功能列表）
    @discardableResult
    func requestAccessPrompt() -> Bool

    /// 一键打开"系统设置 -> 隐私与安全性 -> 辅助功能"页面
    func openSystemSettings()
}

/// 模拟按键合成协议（封装 CGEvent 发送 ⌘V）
public protocol KeyEventSynthesizing: Sendable {
    /// 等待可能残留的物理修饰键（如 ⇧/⌥/⌃）释放（带极短超时，防止 ⇧Enter 污染 ⌘V）
    func waitForConflictingModifiersRelease() async

    /// 通过 CGEvent 发送纯 ⌘V 按键事件（使用虚拟键码 kVK_ANSI_V，不受当前输入法影响）
    func sendCommandV() throws
}

/// 粘贴服务协议（SPEC 3.5：写回 NSPasteboard -> 关闭面板 -> CGEvent 模拟 ⌘V，无权限自动降级）
@MainActor
public protocol PasteServiceProtocol: AnyObject {
    /// 执行粘贴流程
    /// - Parameters:
    ///   - item: 目标完整剪贴板条目
    ///   - asPlainText: 是否以纯文本粘贴（对应 ⇧Enter 去除格式）
    ///   - beforeSynthesizingKey: 写回剪贴板完成后、模拟按键之前调用（用于关闭面板并归还键盘焦点）
    func paste(
        item: ClipItem,
        asPlainText: Bool,
        beforeSynthesizingKey: @escaping @MainActor () async -> Void
    ) async throws -> PasteOutcome

    /// 仅复制到剪贴板，不模拟粘贴（对应 ⌘C）
    func copyOnly(item: ClipItem) async throws -> PasteOutcome
}
