// FloatingPanel.swift
// Non-activating NSPanel：唤出时不抢走前台应用焦点，820×520 液态毛玻璃（方案 A+），
// 支持 3 种定位模式（屏幕居中 / 跟随鼠标 / 跟随输入光标 Caret 自动降级）与固定窗口拖拽

import AppKit
import ApplicationServices

/// 面板唤出定位模式（持久化于 UserDefaults）
enum PanelPositionMode: String, CaseIterable, Identifiable {
    /// 鼠标指针所在屏幕水平居中、距顶 22%（默认）
    case screenCenter = "screen_center"
    /// 跟随鼠标指针位置（自动钳制在屏幕可见区域内）
    case mouseCursor = "mouse_cursor"
    /// 跟随当前焦点输入光标 Caret（不可用或无权限时自动降级到鼠标位置）
    case textCaret = "text_caret"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .screenCenter: return "屏幕居中"
        case .mouseCursor: return "跟随鼠标"
        case .textCaret: return "跟随光标"
        }
    }

    var menuDescription: String {
        switch self {
        case .screenCenter: return "在鼠标所在屏幕居中偏上显示"
        case .mouseCursor: return "紧贴当前鼠标指针附近弹出"
        case .textCaret: return "紧贴输入光标弹出（不可用时自动降级到鼠标）"
        }
    }

    var symbolName: String {
        switch self {
        case .screenCenter: return "macwindow"
        case .mouseCursor: return "cursorarrow"
        case .textCaret: return "character.cursor.ibeam"
        }
    }
}

/// 面板视觉外观模式（默认深色液态毛玻璃，与方案 A+ 设计稿完全一致）
enum PanelAppearanceMode: String, CaseIterable, Identifiable {
    case darkGlass = "dark_glass"
    case lightGlass = "light_glass"
    case system = "system"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .darkGlass: return "深色毛玻璃"
        case .lightGlass: return "浅色毛玻璃"
        case .system: return "跟随系统"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .darkGlass: return NSAppearance(named: .darkAqua)
        case .lightGlass: return NSAppearance(named: .aqua)
        case .system: return nil
        }
    }
}

/// 持久化面板定位与外观偏好
final class PanelPositionStore {
    static let shared = PanelPositionStore()
    private static let key = "com.hopclip.panel.positionMode"
    private static let appearanceKey = "com.hopclip.panel.appearanceMode"

    var mode: PanelPositionMode {
        get {
            guard let raw = UserDefaults.standard.string(forKey: Self.key),
                  let parsed = PanelPositionMode(rawValue: raw) else {
                return .screenCenter
            }
            return parsed
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.key)
        }
    }

    var appearanceMode: PanelAppearanceMode {
        get {
            guard let raw = UserDefaults.standard.string(forKey: Self.appearanceKey),
                  let parsed = PanelAppearanceMode(rawValue: raw) else {
                return .darkGlass
            }
            return parsed
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.appearanceKey)
        }
    }
}

/// 通过辅助功能 API 读取当前前台应用输入光标（Caret）屏幕位置（AppKit 坐标系）
enum CaretLocator {
    /// 返回输入光标在 AppKit 屏幕坐标系下的矩形；无权限或目标应用不支持时返回 nil
    static func currentCaretRectInCocoa() -> NSRect? {
        guard AXIsProcessTrusted() else { return nil }
        guard let primaryScreenHeight = NSScreen.screens.first?.frame.height else { return nil }

        let systemWide = AXUIElementCreateSystemWide()
        var focusedObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedObj
        ) == .success,
              let focusedElement = focusedObj else {
            return nil
        }

        let axElement = focusedElement as! AXUIElement

        var selectedRangeObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            axElement,
            kAXSelectedTextRangeAttribute as CFString,
            &selectedRangeObj
        ) == .success,
              let selectedRange = selectedRangeObj else {
            return nil
        }

        var boundsObj: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            axElement,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            selectedRange,
            &boundsObj
        ) == .success,
              let boundsValue = boundsObj,
              CFGetTypeID(boundsValue) == AXValueGetTypeID() else {
            return nil
        }

        var axRect = CGRect.zero
        guard AXValueGetValue(boundsValue as! AXValue, .cgRect, &axRect) else {
            return nil
        }

        // 过滤部分 Electron / 浏览器返回的无效零坐标或异常整屏矩形
        guard axRect.width >= 0, axRect.height > 0, axRect.height < 400,
              !(axRect.origin.x == 0 && axRect.origin.y == 0) else {
            return nil
        }

        // Quartz 坐标（主屏左上角原点，Y 向下）→ AppKit 坐标（主屏左下角原点，Y 向上）
        let cocoaY = primaryScreenHeight - (axRect.origin.y + axRect.height)
        return NSRect(x: axRect.origin.x, y: cocoaY, width: axRect.width, height: axRect.height)
    }
}

/// 方案 A+ 无焦点浮动面板（820×520，14pt 圆角，液态毛玻璃）
final class FloatingPanel: NSPanel {
    /// 面板尺寸（SPEC 7.2：宽 820pt，高 520pt）
    static let panelSize = NSSize(width: 820, height: 520)
    /// 居中模式垂直偏移比例（距屏幕顶部约 20%）
    static let topOffsetRatio: CGFloat = 0.20
    /// 淡入淡出动画时长（0.12s，不做缩放或位移动画）
    static let fadeDuration: TimeInterval = 0.12

    /// 递增代际号，用于取消上一次尚未结束的淡出隐藏回调
    private var animationGeneration: UInt64 = 0

    /// 固定窗口模式下允许用户拖动面板位置
    var allowsDragging: Bool = false {
        didSet {
            isMovable = allowsDragging
            isMovableByWindowBackground = allowsDragging
        }
    }

    init(contentView: NSView) {
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        self.isFloatingPanel = true
        // 使用 .popUpMenu 层级（101），确保位于模态配置窗（8）、Utility 面板（19）、状态栏浮窗（25~28）等所有常规/浮动窗口之上，
        // 同时仍允许面板内 NSMenu 下拉菜单、中文 IME 候选框与 Tooltip（103）正常覆盖在面板上方
        self.level = .popUpMenu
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
        self.applyAppearance(PanelPositionStore.shared.appearanceMode)
    }

    /// 应用面板外观（默认 .darkAqua 深色液态毛玻璃，避免系统浅色模式下混成灰底）
    func applyAppearance(_ mode: PanelAppearanceMode) {
        self.appearance = mode.nsAppearance
    }

    // 允许内部搜索框接收键盘输入（含中文输入法），但不成为主窗口也不激活 App
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// 按当前选择的定位模式计算并设置面板位置
    func position(using mode: PanelPositionMode) {
        let size = Self.panelSize

        switch mode {
        case .screenCenter:
            positionCenteredOnMouseScreen(size: size)

        case .mouseCursor:
            positionNearPoint(NSEvent.mouseLocation, size: size, preferBelowAnchor: true)

        case .textCaret:
            if let caretRect = CaretLocator.currentCaretRectInCocoa() {
                positionNearCaret(caretRect, size: size)
            } else {
                // 无辅助功能权限或目标应用不支持 Caret 查询时，自动降级到鼠标指针附近
                positionNearPoint(NSEvent.mouseLocation, size: size, preferBelowAnchor: true)
            }
        }
    }

    private func positionCenteredOnMouseScreen(size: NSSize) {
        let mouseLocation = NSEvent.mouseLocation
        let targetScreen = screenContaining(point: mouseLocation)
        guard let visibleFrame = targetScreen?.visibleFrame else { return }

        let originX = visibleFrame.minX + (visibleFrame.width - size.width) / 2.0
        let desiredOriginY = visibleFrame.maxY - (visibleFrame.height * Self.topOffsetRatio) - size.height
        applyClampedFrame(x: originX, y: desiredOriginY, size: size, within: visibleFrame)
    }

    private func positionNearPoint(_ point: NSPoint, size: NSSize, preferBelowAnchor: Bool) {
        let targetScreen = screenContaining(point: point)
        guard let visibleFrame = targetScreen?.visibleFrame else { return }

        let offsetX: CGFloat = 14
        let offsetY: CGFloat = 14
        let desiredX = point.x + offsetX
        let desiredY: CGFloat
        if preferBelowAnchor {
            // 优先放到鼠标下方；若下方空间不够则翻到上方
            let belowY = point.y - size.height - offsetY
            desiredY = belowY >= visibleFrame.minY + 12 ? belowY : point.y + offsetY
        } else {
            desiredY = point.y + offsetY
        }
        applyClampedFrame(x: desiredX, y: desiredY, size: size, within: visibleFrame)
    }

    private func positionNearCaret(_ caretRect: NSRect, size: NSSize) {
        let anchor = NSPoint(x: caretRect.minX, y: caretRect.minY)
        let targetScreen = screenContaining(point: anchor)
        guard let visibleFrame = targetScreen?.visibleFrame else { return }

        let gap: CGFloat = 8
        let belowY = caretRect.minY - size.height - gap
        let aboveY = caretRect.maxY + gap
        let desiredY = (belowY >= visibleFrame.minY + 12) ? belowY : aboveY
        applyClampedFrame(x: caretRect.minX, y: desiredY, size: size, within: visibleFrame)
    }

    private func screenContaining(point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func applyClampedFrame(x: CGFloat, y: CGFloat, size: NSSize, within visibleFrame: NSRect) {
        let margin: CGFloat = 12
        let maxX = max(visibleFrame.minX + margin, visibleFrame.maxX - size.width - margin)
        let maxY = max(visibleFrame.minY + margin, visibleFrame.maxY - size.height - margin)
        let clampedX = max(visibleFrame.minX + margin, min(x, maxX))
        let clampedY = max(visibleFrame.minY + margin, min(y, maxY))
        setFrame(NSRect(x: round(clampedX), y: round(clampedY), width: size.width, height: size.height), display: true)
    }

    /// 0.12s 淡入显示（绝不调用 NSApp.activate，确保前台应用不失去焦点）
    func showAnimated(mode: PanelPositionMode, keepCurrentPosition: Bool = false) {
        animationGeneration &+= 1
        if !keepCurrentPosition {
            position(using: mode)
        }

        alphaValue = 0.0
        level = .popUpMenu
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
