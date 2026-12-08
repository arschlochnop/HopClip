// StatusBarController.swift
// 原生 AppKit NSStatusItem 菜单栏控制器（替代 SwiftUI MenuBarExtra，避免 macOS 26 Control Center 触发 terminationOnRemoval 导致应用启动即退出）

import AppKit
import Combine
import Foundation

/// 管理顶部状态栏图标与完整菜单（LSUIElement 菜单栏应用）
@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    private let appState: AppRuntimeState
    private let statusItem: NSStatusItem
    private let menu: NSMenu
    private var cancellables = Set<AnyCancellable>()

    init(appState: AppRuntimeState) {
        self.appState = appState
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.menu = NSMenu()
        super.init()

        // 使用独立 autosaveName 避开 macOS 26 Control Center 可能缓存的旧 Item-0 隐藏状态，且不启用 terminationOnRemoval
        statusItem.autosaveName = "HopClipMainStatusItem"
        statusItem.behavior = []
        statusItem.isVisible = true
        statusItem.menu = menu
        menu.delegate = self

        updateIcon(isPaused: appState.isPaused)
        rebuildMenu()

        appState.$isPaused
            .receive(on: RunLoop.main)
            .sink { [weak self] paused in
                self?.updateIcon(isPaused: paused)
            }
            .store(in: &cancellables)
    }

    func invalidate() {
        cancellables.removeAll()
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    private func updateIcon(isPaused: Bool) {
        guard let button = statusItem.button else { return }
        button.imagePosition = .imageOnly
        if isPaused {
            button.image = MenuBarIconFactory.pausedClipboardIcon
            button.toolTip = "HopClip（已暂停记录）"
        } else {
            let config = NSImage.SymbolConfiguration(pointSize: 14.5, weight: .medium)
            let icon = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "HopClip")?
                .withSymbolConfiguration(config)
            icon?.isTemplate = true
            button.image = icon
            button.toolTip = "HopClip"
        }
        statusItem.isVisible = true
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        appState.refreshAccessibilityStatus()
        rebuildMenu()
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        if let errorMessage = appState.initializationError {
            let errItem = NSMenuItem(title: "存储初始化失败：\(errorMessage)", action: nil, keyEquivalent: "")
            errItem.isEnabled = false
            menu.addItem(errItem)
        } else {
            let openItem = NSMenuItem(
                title: "打开剪贴板历史",
                action: #selector(handleOpenPanel),
                keyEquivalent: ""
            )
            openItem.target = self
            menu.addItem(openItem)

            menu.addItem(.separator())

            let pauseTitle = appState.isPaused ? "恢复记录" : "暂停记录"
            let pauseItem = NSMenuItem(
                title: pauseTitle,
                action: #selector(handleTogglePause),
                keyEquivalent: ""
            )
            pauseItem.target = self
            menu.addItem(pauseItem)

            if !appState.isAccessibilityTrusted {
                let axItem = NSMenuItem(
                    title: "授予辅助功能权限…",
                    action: #selector(handleShowAccessibilityGuide),
                    keyEquivalent: ""
                )
                axItem.target = self
                menu.addItem(axItem)
            }

            let settingsItem = NSMenuItem(
                title: "设置…",
                action: #selector(handleShowSettings),
                keyEquivalent: ","
            )
            settingsItem.target = self
            menu.addItem(settingsItem)

            menu.addItem(.separator())

            let updateItem = NSMenuItem(
                title: "检查更新…",
                action: #selector(handleCheckUpdates),
                keyEquivalent: ""
            )
            updateItem.target = self
            menu.addItem(updateItem)

            let aboutItem = NSMenuItem(
                title: "关于 \(AppShellConfig.metadata.appName)",
                action: #selector(handleShowAbout),
                keyEquivalent: ""
            )
            aboutItem.target = self
            menu.addItem(aboutItem)

            let feedbackItem = NSMenuItem(
                title: "反馈问题…",
                action: #selector(handleFeedback),
                keyEquivalent: ""
            )
            feedbackItem.target = self
            menu.addItem(feedbackItem)

            if let lastError = appState.lastMonitorError {
                menu.addItem(.separator())
                let errItem = NSMenuItem(title: "最近错误：\(lastError)", action: nil, keyEquivalent: "")
                errItem.isEnabled = false
                menu.addItem(errItem)
            }
        }

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "退出 \(AppShellConfig.metadata.appName)",
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - 菜单动作

    @objc private func handleOpenPanel() {
        // 等 NSMenu 关闭后再唤出浮动面板，防止菜单收起时抢走面板 key 状态
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.appState.showPanel()
        }
    }

    @objc private func handleTogglePause() {
        appState.togglePause()
    }

    @objc private func handleShowAccessibilityGuide() {
        appState.showAccessibilityGuide()
    }

    @objc private func handleShowSettings() {
        appState.showSettings()
    }

    @objc private func handleCheckUpdates() {
        appState.checkForUpdates()
    }

    @objc private func handleShowAbout() {
        appState.showAboutWindow()
    }

    @objc private func handleFeedback() {
        appState.openFeedbackIssue()
    }

    @objc private func handleQuit() {
        appState.stop()
        NSApplication.shared.terminate(nil)
    }
}
