// PasteService.swift
// 粘贴服务核心实现：写回 NSPasteboard -> 关闭面板 -> 权限检测 -> CGEvent 模拟 ⌘V（无权限优雅降级）

import Foundation

/// 粘贴服务默认实现（SPEC 3.5）
@MainActor
public final class PasteService: PasteServiceProtocol {
    /// 关闭面板后等待焦点稳定再发送 ⌘V 的默认间隔（35ms）
    public nonisolated static let defaultSettleDelayNanoseconds: UInt64 = 35_000_000

    private let clipboardWriter: ClipboardWriter
    private let accessibilityChecker: any AccessibilityChecking
    private let keySynthesizer: any KeyEventSynthesizing
    private let settleDelayNanoseconds: UInt64

    public init(
        clipboardWriter: ClipboardWriter,
        accessibilityChecker: any AccessibilityChecking = AccessibilityChecker(),
        keySynthesizer: any KeyEventSynthesizing = CGEventKeySynthesizer(),
        settleDelayNanoseconds: UInt64 = PasteService.defaultSettleDelayNanoseconds
    ) {
        self.clipboardWriter = clipboardWriter
        self.accessibilityChecker = accessibilityChecker
        self.keySynthesizer = keySynthesizer
        self.settleDelayNanoseconds = settleDelayNanoseconds
    }

    public func paste(
        item: ClipItem,
        asPlainText: Bool,
        beforeSynthesizingKey: @escaping @MainActor () async -> Void
    ) async throws -> PasteOutcome {
        // 1. 将完整内容写回 NSPasteboard（自动防自身重复记录，且更新 last_used_at 与 use_count + 1）
        try await clipboardWriter.write(
            item: item,
            asPlainText: asPlainText,
            recordUsage: true
        )

        // 2. 关闭面板，确保键盘焦点已完全归还给原前台应用
        await beforeSynthesizingKey()

        // 3. 检测辅助功能权限：未授权时降级为“仅复制到剪贴板”并交由 UI 提示
        guard accessibilityChecker.isTrusted else {
            return .copiedWithoutAccessibilityPermission
        }

        // 4. 等待短暂稳定窗口与残留修饰键（如 ⇧）释放，再通过 CGEvent 发送 ⌘V
        if settleDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: settleDelayNanoseconds)
        }
        await keySynthesizer.waitForConflictingModifiersRelease()
        try keySynthesizer.sendCommandV()

        return .pasted
    }

    public func copyOnly(item: ClipItem) async throws -> PasteOutcome {
        try await clipboardWriter.write(
            item: item,
            asPlainText: false,
            recordUsage: false
        )
        return .copiedOnly
    }
}
