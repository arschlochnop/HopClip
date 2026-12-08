// AccessibilityGuideView.swift
// 首次启动辅助功能权限引导窗口与一键跳转系统设置（SPEC 3.5）

import AppKit
import HopClipCore
import SwiftUI

/// 负责展示与管理辅助功能权限引导窗口的控制器
@MainActor
final class AccessibilityGuideWindowController: NSObject, NSWindowDelegate {
    private let accessibilityChecker: any AccessibilityChecking
    private let onTrustChanged: (Bool) -> Void
    private var window: NSWindow?
    private var viewModel: AccessibilityGuideViewModel?

    init(
        accessibilityChecker: any AccessibilityChecking,
        onTrustChanged: @escaping (Bool) -> Void
    ) {
        self.accessibilityChecker = accessibilityChecker
        self.onTrustChanged = onTrustChanged
    }

    func show() {
        if let existingWindow = window {
            viewModel?.refreshStatus()
            existingWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let vm = AccessibilityGuideViewModel(
            accessibilityChecker: accessibilityChecker,
            onTrustChanged: onTrustChanged
        )
        self.viewModel = vm

        let contentView = AccessibilityGuideView(
            viewModel: vm,
            onClose: { [weak self] in
                self?.close()
            }
        )

        let hostingController = NSHostingController(rootView: contentView)
        let newWindow = NSWindow(contentViewController: hostingController)
        newWindow.title = "HopClip 辅助功能权限"
        newWindow.styleMask = [.titled, .closable]
        newWindow.isReleasedWhenClosed = false
        newWindow.setContentSize(NSSize(width: 440, height: 270))
        newWindow.center()
        newWindow.delegate = self

        self.window = newWindow
        vm.startPolling()

        newWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        viewModel?.stopPolling()
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        viewModel?.stopPolling()
        window = nil
        viewModel = nil
    }
}

@MainActor
private final class AccessibilityGuideViewModel: ObservableObject {
    @Published private(set) var isTrusted: Bool

    private let accessibilityChecker: any AccessibilityChecking
    private let onTrustChanged: (Bool) -> Void
    private var pollTimer: Timer?

    init(
        accessibilityChecker: any AccessibilityChecking,
        onTrustChanged: @escaping (Bool) -> Void
    ) {
        self.accessibilityChecker = accessibilityChecker
        self.onTrustChanged = onTrustChanged
        self.isTrusted = accessibilityChecker.isTrusted
    }

    deinit {
        pollTimer?.invalidate()
    }

    func startPolling() {
        stopPolling()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshStatus()
            }
        }
    }

    func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func refreshStatus() {
        let trusted = accessibilityChecker.isTrusted
        if trusted != isTrusted {
            isTrusted = trusted
            onTrustChanged(trusted)
        }
        if trusted {
            stopPolling()
        }
    }

    func openAccessibilitySettings() {
        // 先调用系统提示把 HopClip 注册到辅助功能列表中，再跳转到设置面板
        _ = accessibilityChecker.requestAccessPrompt()
        accessibilityChecker.openSystemSettings()
        refreshStatus()
    }
}

private struct AccessibilityGuideView: View {
    @ObservedObject var viewModel: AccessibilityGuideViewModel
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: viewModel.isTrusted ? "checkmark.shield.fill" : "hand.raised.circle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(viewModel.isTrusted ? Color.green : Color.accentColor)

                VStack(alignment: .leading, spacing: 4) {
                    Text(viewModel.isTrusted ? "已授予辅助功能权限" : "需要辅助功能权限以自动粘贴")
                        .font(.system(size: 16, weight: .semibold))
                    Text(viewModel.isTrusted
                         ? "现在可以在历史面板按 Enter / ⌘1~9 直接粘贴到当前应用。"
                         : "HopClip 需要辅助功能权限模拟 ⌘V，将选中的剪贴板记录自动粘贴回当前应用。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !viewModel.isTrusted {
                VStack(alignment: .leading, spacing: 6) {
                    Text("开启步骤：")
                        .font(.system(size: 12, weight: .medium))
                    Text("1. 点击下方「打开系统设置」前往 隐私与安全性 → 辅助功能")
                    Text("2. 在列表中打开 HopClip 开关（若列表未显示可点 + 手动添加）")
                    Text("提示：未授权时仍可正常记录与搜索，选中条目将降级为「仅复制到剪贴板」。")
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 12))
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
            }

            Spacer(minLength: 0)

            HStack {
                if !viewModel.isTrusted {
                    Button("稍后再说") {
                        onClose()
                    }
                    .keyboardShortcut(.cancelAction)

                    Spacer()

                    Button("打开系统设置") {
                        viewModel.openAccessibilitySettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Spacer()

                    Button("开始使用") {
                        onClose()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 440, height: 270)
    }
}
