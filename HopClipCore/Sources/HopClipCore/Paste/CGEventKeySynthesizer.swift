// CGEventKeySynthesizer.swift
// 使用 CoreGraphics CGEvent 模拟 ⌘V 粘贴（使用虚拟键码 kVK_ANSI_V，不受当前中英文输入法影响）

import CoreGraphics
import Foundation

/// 按键合成错误
public enum KeyEventSynthesisError: Error, LocalizedError, Equatable {
    case eventCreationFailed

    public var errorDescription: String? {
        switch self {
        case .eventCreationFailed:
            return "无法创建 CGEvent 模拟粘贴事件"
        }
    }
}

/// 基于 CGEvent 的 ⌘V 模拟按键实现
public final class CGEventKeySynthesizer: KeyEventSynthesizing, Sendable {
    /// macOS 虚拟键码 kVK_ANSI_V（物理 V 键位置，避免受中文输入法或键盘布局干扰）
    private static let virtualKeyV: CGKeyCode = 0x09

    /// 等待冲突修饰键（⇧/⌥/⌃）释放的最大轮询次数与步长（总计至多 150ms）
    private let maxWaitIterations: Int
    private let pollStepNanoseconds: UInt64

    public init(
        maxWaitIterations: Int = 10,
        pollStepNanoseconds: UInt64 = 15_000_000
    ) {
        self.maxWaitIterations = max(0, maxWaitIterations)
        self.pollStepNanoseconds = pollStepNanoseconds
    }

    public func waitForConflictingModifiersRelease() async {
        // 当用户刚按完 ⇧Enter 或 ⌥⌘C / ⌘1 时，若手指短暂未松开 ⇧/⌥/⌃，等待其释放避免变成 ⇧⌘V
        let conflictingMask: CGEventFlags = [.maskShift, .maskAlternate, .maskControl]
        for _ in 0..<maxWaitIterations {
            let currentFlags = CGEventSource.flagsState(.combinedSessionState)
            if currentFlags.intersection(conflictingMask).isEmpty {
                return
            }
            try? await Task.sleep(nanoseconds: pollStepNanoseconds)
        }
    }

    public func sendCommandV() throws {
        guard let source = CGEventSource(stateID: .hidSystemState)
            ?? CGEventSource(stateID: .combinedSessionState) else {
            throw KeyEventSynthesisError.eventCreationFailed
        }

        guard let keyDown = CGEvent(
            keyboardEventSource: source,
            virtualKey: Self.virtualKeyV,
            keyDown: true
        ),
        let keyUp = CGEvent(
            keyboardEventSource: source,
            virtualKey: Self.virtualKeyV,
            keyDown: false
        ) else {
            throw KeyEventSynthesisError.eventCreationFailed
        }

        // 显式指定纯净的 .maskCommand，消除其他修饰键残留
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }
}
