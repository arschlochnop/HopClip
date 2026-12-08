// PanelController.swift
// 管理历史面板的全局快捷键、显隐状态、焦点控制、点击外部关闭以及完整键盘快捷键分发

import AppKit
import KeyboardShortcuts
import SwiftUI

/// 控制 FloatingPanel 生命周期与键盘事件分发的控制器
@MainActor
final class PanelController {
    let viewModel: PanelViewModel
    private let panel: FloatingPanel
    private let fallbackToast = FallbackToastController()
    private weak var searchTextField: NSTextField?

    private var localKeyMonitor: Any?
    private var globalClickMonitor: Any?
    private var resignKeyObserver: NSObjectProtocol?
    /// 记录最近一次唤出时间，防止从状态栏菜单点击唤出时菜单收起瞬间的 didResignKey 误关面板
    private var lastShownAt: TimeInterval = 0

    var isVisible: Bool {
        panel.isVisible
    }

    init(viewModel: PanelViewModel) {
        self.viewModel = viewModel

        var focusFieldBridge: ((NSTextField) -> Void)?
        var refocusHandler: (() -> Void)?

        let rootView = HistoryPanelView(
            viewModel: viewModel,
            onSearchFieldReady: { textField in
                focusFieldBridge?(textField)
            },
            onRequestFocusSearchField: {
                refocusHandler?()
            }
        )

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.translatesAutoresizingMaskIntoConstraints = false

        // 外层使用 NSVisualEffectView 提供方案 A+ 液态毛玻璃材质与 14pt 连续圆角（SPEC 7.2）
        let effectView = NSVisualEffectView(frame: NSRect(origin: .zero, size: FloatingPanel.panelSize))
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 14
        effectView.layer?.cornerCurve = .continuous
        effectView.layer?.masksToBounds = true

        effectView.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: effectView.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: effectView.bottomAnchor)
        ])

        self.panel = FloatingPanel(contentView: effectView)

        focusFieldBridge = { [weak self] textField in
            guard let self else { return }
            self.searchTextField = textField
            if self.panel.isVisible {
                self.focusSearchField()
            }
        }
        refocusHandler = { [weak self] in
            self?.focusSearchField()
        }

        viewModel.onDismissRequested = { [weak self] in
            self?.hide()
        }
        viewModel.onDismissAndAwaitHidden = { [weak self] in
            await self?.prepareForPasteIntoFrontmostApp()
        }
        viewModel.onWindowPinChanged = { [weak self] pinned in
            self?.panel.allowsDragging = pinned
        }
        viewModel.onPositionModeChanged = { [weak self] mode in
            guard let self, self.panel.isVisible else { return }
            self.panel.position(using: mode)
        }
        viewModel.onAppearanceModeChanged = { [weak self] mode in
            self?.panel.applyAppearance(mode)
        }
        viewModel.onPasteFallbackWithoutPermission = { [weak self] in
            self?.fallbackToast.show(message: "已复制到剪贴板（无辅助功能权限，请按 ⌘V 粘贴）")
        }
        viewModel.onToastMessage = { [weak self] message in
            self?.fallbackToast.show(message: message)
        }

        registerGlobalShortcut()
    }

    deinit {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
        }
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
        }
        if let resignKeyObserver {
            NotificationCenter.default.removeObserver(resignKeyObserver)
        }
    }

    // MARK: - 全局快捷键注册（默认 ⌥⌘C）

    private func registerGlobalShortcut() {
        KeyboardShortcuts.onKeyDown(for: .toggleHistoryPanel) { [weak self] in
            Task { @MainActor [weak self] in
                self?.toggle()
            }
        }
    }

    // MARK: - 显隐控制

    func toggle() {
        if panel.isVisible {
            hide()
        } else {
            show()
        }
    }

    /// 唤出面板：绝不激活 HopClip 应用，确保前台应用保持激活状态与焦点不丢失
    func show() {
        lastShownAt = Date().timeIntervalSince1970
        panel.applyAppearance(PanelPositionStore.shared.appearanceMode)
        panel.allowsDragging = viewModel.isWindowPinned
        viewModel.onPanelWillShow()
        panel.showAnimated(mode: viewModel.positionMode)
        focusSearchField()
        // 首次唤出时 SwiftUI 可能在下一轮布局才创建 NSTextField，延迟一帧兜底聚焦
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.focusSearchField()
        }
        installEventMonitors()
    }

    /// 隐藏面板并清理监听器与预览内存
    func hide() {
        removeEventMonitors()
        panel.hideAnimated { [weak self] in
            self?.viewModel.onPanelDidHide()
        }
    }

    /// 粘贴前准备：非固定态关闭面板并归还焦点；固定窗口态保持面板可见但将焦点归还给前台应用
    func prepareForPasteIntoFrontmostApp() async {
        if viewModel.isWindowPinned {
            if let frontmost = NSWorkspace.shared.frontmostApplication,
               frontmost.bundleIdentifier != Bundle.main.bundleIdentifier {
                frontmost.activate(options: [])
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
            return
        }
        await hideAndWait()
    }

    /// 隐藏面板并挂起直到 orderOut(nil) 完成（确保键盘焦点已完整归还给原前台应用再发 CGEvent ⌘V）
    func hideAndWait() async {
        removeEventMonitors()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            panel.hideAnimated { [weak self] in
                self?.viewModel.onPanelDidHide()
                continuation.resume()
            }
        }
    }

    func focusSearchField() {
        guard let searchTextField else { return }
        panel.makeFirstResponder(searchTextField)
    }

    // MARK: - 事件监听（键盘操作 + 点击面板外部关闭）

    private func installEventMonitors() {
        removeEventMonitors()

        // 1. 本地键盘监听：在 non-activating panel 中可靠捕获全部快捷键，同时严格兼容中文 IME 组合态
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible, event.window === self.panel else {
                return event
            }
            return self.handleKeyDown(event)
        }

        // 2. 全局鼠标点击监听：非固定模式下点击面板外部任意位置即关闭面板
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.panel.isVisible, !self.viewModel.isWindowPinned else { return }
                let clickPoint = NSEvent.mouseLocation
                if !self.panel.frame.contains(clickPoint) {
                    self.hide()
                }
            }
        }

        // 3. 面板失去 key 窗口状态（如 Command+Tab 切换应用）时关闭（固定窗口态跳过，且避开菜单弹窗或刚唤出 200ms 内的瞬态过渡）
        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.panel.isVisible, !self.viewModel.isWindowPinned else { return }
                if Date().timeIntervalSince1970 - self.lastShownAt < 0.2 {
                    return
                }
                // 若正在打开面板内部 NSMenu / Popover 菜单，不要误关面板
                if self.panel.attachedSheet != nil || !(self.panel.childWindows?.isEmpty ?? true) {
                    return
                }
                self.hide()
            }
        }
    }

    private func removeEventMonitors() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let resignKeyObserver {
            NotificationCenter.default.removeObserver(resignKeyObserver)
            self.resignKeyObserver = nil
        }
    }

    /// 判断搜索框当前是否正处于中文/日文输入法拼写组合态（hasMarkedText）
    private var isComposingIME: Bool {
        guard let fieldEditor = searchTextField?.currentEditor() as? NSTextInputClient else {
            return false
        }
        return fieldEditor.hasMarkedText()
    }

    /// 判断搜索框内是否有用户选中的文字（用于决定 ⌘C 是复制搜索框文字还是复制剪贴板历史条目）
    private var hasSelectedSearchText: Bool {
        guard let textView = searchTextField?.currentEditor() as? NSTextView else {
            return false
        }
        return textView.selectedRange().length > 0
    }

    /// 键盘快捷键分发（SPEC 3.3 全套键位）
    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let hasCommand = flags.contains(.command)
        let hasShift = flags.contains(.shift)
        let hasOption = flags.contains(.option)
        let hasControl = flags.contains(.control)

        // 正在就地编辑或打开面板内弹窗（标签 / 别名）时，放行正常输入键给子输入框
        if viewModel.isInputCapturedBySubEditor {
            // Esc：关闭子弹窗或取消就地编辑，并将焦点还给搜索框
            if event.keyCode == 53 && flags.isEmpty {
                if viewModel.activeOverlay != nil {
                    viewModel.closeOverlay()
                } else if viewModel.isEditingInline {
                    viewModel.cancelInlineEdit()
                }
                focusSearchField()
                return nil
            }
            // 就地编辑态支持 ⌘Enter 保存、⌘⇧Enter 保存并粘贴
            if viewModel.isEditingInline && hasCommand && !hasOption && !hasControl && (event.keyCode == 36 || event.keyCode == 76) {
                viewModel.saveInlineEdit(andPaste: hasShift)
                focusSearchField()
                return nil
            }
            return event
        }

        // 中文输入法组合态下，所有无 ⌘/⌥ 修饰的键（如 Enter 上屏、方向键选词、Esc 取消拼音）全部放行给 IME
        if !hasCommand && !hasOption && isComposingIME {
            return event
        }

        // ⌥ + 单个字母/数字：直达已绑定的置顶专属热键条目
        if hasOption && !hasCommand && !hasControl && !hasShift,
           let raw = event.charactersIgnoringModifiers,
           let ch = raw.first,
           ch.isASCII && (ch.isLetter || ch.isNumber) {
            viewModel.performPinShortcut(String(ch))
            return nil
        }

        // Esc：关闭面板
        if event.keyCode == 53 && flags.isEmpty {
            hide()
            return nil
        }

        // ↑ / ↓：上下移动选中条目
        if event.keyCode == 126 && !hasCommand && !hasOption && !hasControl {
            viewModel.moveSelection(delta: -1)
            return nil
        }
        if event.keyCode == 125 && !hasCommand && !hasOption && !hasControl {
            viewModel.moveSelection(delta: 1)
            return nil
        }

        // Enter / ⇧Enter（含主键盘 Return 36 与小键盘 Enter 76）
        if (event.keyCode == 36 || event.keyCode == 76) && !hasCommand && !hasOption && !hasControl {
            viewModel.performPrimaryActionOnSelected(asPlainText: hasShift)
            return nil
        }

        // 含 ⌘ 的快捷键
        if hasCommand && !hasOption && !hasControl {
            // ⌘⌫（Delete / Backspace: 51，Forward Delete: 117）：删除当前条目
            if (event.keyCode == 51 || event.keyCode == 117) && !hasShift {
                viewModel.deleteSelected()
                return nil
            }

            if let char = event.charactersIgnoringModifiers?.lowercased() {
                // ⌘1 ~ ⌘9：快速操作当前结果集的前 9 条
                if !hasShift, let number = Int(char), (1...9).contains(number) {
                    viewModel.performQuickAction(at: number - 1, asPlainText: false)
                    return nil
                }

                // ⌘P：置顶 / 取消置顶
                if char == "p" && !hasShift {
                    viewModel.togglePinSelected()
                    return nil
                }

                // ⌘C：仅复制当前选中历史条目不粘贴（若搜索框内有选区，则交由搜索框执行标准复制）
                if char == "c" && !hasShift {
                    if hasSelectedSearchText {
                        return event
                    }
                    viewModel.copySelectedOnly()
                    return nil
                }
            }
        }

        return event
    }
}
