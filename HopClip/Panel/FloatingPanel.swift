// FloatingPanel.swift
// Non-activating NSPanel：唤出时不抢走前台应用焦点，固定 760×480，出现在鼠标所在屏水平居中、距顶 22%，0.12s 淡入淡出

import AppKit

/// 对标 Alfred / Spotlight 的无焦点浮动面板
final class FloatingPanel: NSPanel {
    /// 固定面板尺寸（SPEC 4.2：宽 760pt，高 480pt）
    static let panelSize = NSSize(width: 760, height: 480)
    /// 垂直偏移比例（SPEC 4.2：距屏幕顶部约 22%）
    static let topOffsetRatio: CGFloat = 0.22
    /// 淡入淡出动画时长（SPEC 4.2：0.12s，不做缩放或位移动画）
    static let fadeDuration: TimeInterval = 0.12

    /// 递增代际号，用于取消上一次尚未结束的淡出隐藏回调
    private var animationGeneration: UInt64 = 0

    init(contentView: NSView) {
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        self.isFloatingPanel = true
        // 位于普通窗口之上，且不抢占系统应用焦点
        self.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.floatingWindow)) + 1)
        self.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .transient,
            .ignoresCycle
        ]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.hidesOnDeactivate = false
        self.isReleasedWhenClosed = false
        self.isMovable = false
        self.isMovableByWindowBackground = false
        self.animationBehavior = .none

        self.contentView = contentView
        self.setContentSize(Self.panelSize)
    }

    // 允许内部搜索框接收键盘输入（含中文输入法），但不成为主窗口也不激活 App
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// 定位到鼠标指针所在屏幕的水平居中、垂直距顶 22%（SPEC 3.3 / 4.2）
    func positionOnMouseScreen() {
        let mouseLocation = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first { screen in
            NSMouseInRect(mouseLocation, screen.frame, false)
        } ?? NSScreen.main ?? NSScreen.screens.first

        guard let visibleFrame = targetScreen?.visibleFrame else { return }

        let size = Self.panelSize
        let originX = visibleFrame.minX + (visibleFrame.width - size.width) / 2.0
        let desiredOriginY = visibleFrame.maxY - (visibleFrame.height * Self.topOffsetRatio) - size.height

        // 防止在小分辨率屏幕上超出可见区域
        let clampedY = max(visibleFrame.minY + 16, min(desiredOriginY, visibleFrame.maxY - size.height - 16))
        let clampedX = max(visibleFrame.minX + 16, min(originX, visibleFrame.maxX - size.width - 16))

        setFrame(NSRect(x: round(clampedX), y: round(clampedY), width: size.width, height: size.height), display: true)
    }

    /// 0.12s 淡入显示（绝不调用 NSApp.activate，确保前台应用不失去焦点）
    func showAnimated() {
        animationGeneration &+= 1
        positionOnMouseScreen()

        alphaValue = 0.0
        orderFrontRegardless()
        makeKey()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            self.animator().alphaValue = 1.0
        }
    }

    /// 0.12s 淡出隐藏
    func hideAnimated(completion: (() -> Void)? = nil) {
        guard isVisible else {
            completion?()
            return
        }

        animationGeneration &+= 1
        let expectedGeneration = animationGeneration

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.fadeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            self.animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                if let self, self.animationGeneration == expectedGeneration {
                    self.orderOut(nil)
                    self.alphaValue = 1.0
                }
                completion?()
            }
        })
    }
}
