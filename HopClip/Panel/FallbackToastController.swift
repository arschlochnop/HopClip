// FallbackToastController.swift
// 无辅助功能权限降级为“仅复制到剪贴板”时的非激活轻量提示条（不抢走前台应用焦点）

import AppKit
import SwiftUI

/// 在鼠标所在屏幕底部居中弹出短时 HUD 提示，完全透传鼠标且绝不抢占焦点
@MainActor
final class FallbackToastController {
    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?

    func show(message: String, duration: TimeInterval = 2.2) {
        dismissTask?.cancel()

        let toastView = ToastPillView(message: message)
        let hostingView = NSHostingView(rootView: toastView)
        let fittingSize = hostingView.fittingSize
        let size = NSSize(
            width: max(220, ceil(fittingSize.width)),
            height: max(36, ceil(fittingSize.height))
        )

        let effectView = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = size.height / 2
        effectView.layer?.masksToBounds = true

        hostingView.frame = effectView.bounds
        hostingView.autoresizingMask = [.width, .height]
        effectView.addSubview(hostingView)

        let toastPanel: NSPanel
        if let existing = panel {
            toastPanel = existing
            toastPanel.contentView = effectView
            toastPanel.setContentSize(size)
        } else {
            let newPanel = NSPanel(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.nonactivatingPanel, .borderless],
                backing: .buffered,
                defer: false
            )
            newPanel.isFloatingPanel = true
            // 略高于 FloatingPanel（.popUpMenu = 101），确保固定面板态或高图层配置窗前仍可见
            newPanel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)) + 1)
            newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            newPanel.isOpaque = false
            newPanel.backgroundColor = .clear
            newPanel.hasShadow = true
            newPanel.ignoresMouseEvents = true
            newPanel.hidesOnDeactivate = false
            newPanel.animationBehavior = .none
            newPanel.contentView = effectView
            self.panel = newPanel
            toastPanel = newPanel
        }

        positionBottomCenterOnMouseScreen(panel: toastPanel, size: size)

        toastPanel.alphaValue = 0
        toastPanel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            toastPanel.animator().alphaValue = 1
        }

        dismissTask = Task { [weak self] in
            let nanos = UInt64(max(0.5, duration) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    private func dismiss() {
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak panel] in
            Task { @MainActor in
                panel?.orderOut(nil)
            }
        })
    }

    private func positionBottomCenterOnMouseScreen(panel: NSPanel, size: NSSize) {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visibleFrame = screen?.visibleFrame else { return }

        let x = visibleFrame.minX + (visibleFrame.width - size.width) / 2
        let y = visibleFrame.minY + 64
        panel.setFrame(NSRect(x: round(x), y: round(y), width: size.width, height: size.height), display: true)
    }
}

private struct ToastPillView: View {
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)

            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
    }
}
