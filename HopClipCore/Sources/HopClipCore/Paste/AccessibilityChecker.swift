// AccessibilityChecker.swift
// macOS 辅助功能（Accessibility）权限检测、授权请求与一键跳转系统设置

import AppKit
import ApplicationServices
import Foundation

/// 系统辅助功能权限检查器
public final class AccessibilityChecker: AccessibilityChecking, Sendable {
    public static let settingsURLString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"

    public init() {}

    public var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    public func requestAccessPrompt() -> Bool {
        // 触发系统级权限检测并把当前 .app 自动注册进「隐私与安全性 -> 辅助功能」列表
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public func openSystemSettings() {
        guard let url = URL(string: Self.settingsURLString) else { return }
        if Thread.isMainThread {
            NSWorkspace.shared.open(url)
        } else {
            DispatchQueue.main.async {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
