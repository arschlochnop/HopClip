// SettingsViewModel.swift
// 设置窗口状态管理：开机自启（SMAppService）、忽略应用列表、存储统计、可选清理策略、流式 JSON 导出与清空历史

import AppKit
import Foundation
import HopClipCore
import ServiceManagement
import UniformTypeIdentifiers

/// 设置窗口共享视图模型
@MainActor
final class SettingsViewModel: ObservableObject {
    // MARK: - 依赖

    private let storage: any ClipStorageProtocol
    private let ignoredAppsStore: IgnoredAppsStore
    private let retentionPolicyStore: RetentionPolicyStore
    private let accessibilityChecker: any AccessibilityChecking
    private let dataDirectoryURL: URL
    private let onAccessibilityTrustChanged: (Bool) -> Void

    // MARK: - 通用（开机自启 & 权限）

    @Published var launchAtLogin: Bool = false
    @Published private(set) var launchAtLoginMessage: String?
    @Published private(set) var isAccessibilityTrusted: Bool = false

    // MARK: - 隐私（忽略应用列表）

    @Published private(set) var ignoredBundleIDs: [String] = []
    @Published var manualBundleIDInput: String = ""

    // MARK: - 存储（统计、清理策略、导出与清空）

    @Published private(set) var stats: StorageStats?
    @Published private(set) var isLoadingStats: Bool = false

    @Published var maxAgeEnabled: Bool = false {
        didSet { persistRetentionPolicyIfReady() }
    }
    @Published var maxAgeDays: Int = 90 {
        didSet { persistRetentionPolicyIfReady() }
    }
    @Published var maxCountEnabled: Bool = false {
        didSet { persistRetentionPolicyIfReady() }
    }
    @Published var maxItemCount: Int = 100_000 {
        didSet { persistRetentionPolicyIfReady() }
    }

    @Published private(set) var isWorkingOnStorage: Bool = false
    @Published private(set) var storageOperationFeedback: String?

    private var isInitialized = false

    init(
        storage: any ClipStorageProtocol,
        ignoredAppsStore: IgnoredAppsStore,
        retentionPolicyStore: RetentionPolicyStore,
        accessibilityChecker: any AccessibilityChecking,
        dataDirectoryURL: URL,
        onAccessibilityTrustChanged: @escaping (Bool) -> Void
    ) {
        self.storage = storage
        self.ignoredAppsStore = ignoredAppsStore
        self.retentionPolicyStore = retentionPolicyStore
        self.accessibilityChecker = accessibilityChecker
        self.dataDirectoryURL = dataDirectoryURL
        self.onAccessibilityTrustChanged = onAccessibilityTrustChanged

        let currentPolicy = retentionPolicyStore.policy
        if let days = currentPolicy.maxAgeDays {
            self.maxAgeEnabled = true
            self.maxAgeDays = days
        }
        if let count = currentPolicy.maxItemCount {
            self.maxCountEnabled = true
            self.maxItemCount = count
        }

        self.ignoredBundleIDs = ignoredAppsStore.bundleIDs
        self.isInitialized = true

        refreshAllStatus()
    }

    // MARK: - 刷新状态

    func refreshAllStatus() {
        refreshLaunchAtLoginStatus()
        refreshAccessibilityStatus()
        ignoredBundleIDs = ignoredAppsStore.bundleIDs
        refreshStats()
    }

    func refreshLaunchAtLoginStatus() {
        let status = SMAppService.mainApp.status
        switch status {
        case .enabled:
            launchAtLogin = true
            launchAtLoginMessage = nil
        case .requiresApproval:
            launchAtLogin = true
            launchAtLoginMessage = "请在「系统设置 → 通用 → 登录项」中允许 HopClip。"
        case .notRegistered, .notFound:
            launchAtLogin = false
            launchAtLoginMessage = nil
        @unknown default:
            launchAtLogin = false
            launchAtLoginMessage = nil
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshLaunchAtLoginStatus()
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            launchAtLoginMessage = "更新开机自启失败：\(error.localizedDescription)（本地调试构建需将 App 放入 /Applications 或完成签名后生效）"
        }
    }

    func refreshAccessibilityStatus() {
        let trusted = accessibilityChecker.isTrusted
        isAccessibilityTrusted = trusted
        onAccessibilityTrustChanged(trusted)
    }

    func openAccessibilitySettings() {
        _ = accessibilityChecker.requestAccessPrompt()
        accessibilityChecker.openSystemSettings()
    }

    // MARK: - 忽略应用管理

    func addManualIgnoredBundleID() {
        let trimmed = manualBundleIDInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        ignoredAppsStore.add(bundleID: trimmed)
        ignoredBundleIDs = ignoredAppsStore.bundleIDs
        manualBundleIDInput = ""
    }

    func pickAppToIgnore() {
        let panel = NSOpenPanel()
        panel.title = "选择要忽略记录的应用"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)

        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let bundleID = Bundle(url: url)?.bundleIdentifier, !bundleID.isEmpty {
                ignoredAppsStore.add(bundleID: bundleID)
            }
        }
        ignoredBundleIDs = ignoredAppsStore.bundleIDs
    }

    func removeIgnoredBundleID(_ bundleID: String) {
        ignoredAppsStore.remove(bundleID: bundleID)
        ignoredBundleIDs = ignoredAppsStore.bundleIDs
    }

    func resetIgnoredAppsToDefaults() {
        ignoredAppsStore.resetToDefaults()
        ignoredBundleIDs = ignoredAppsStore.bundleIDs
    }

    func displayName(forBundleID bundleID: String) -> String {
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
           let bundle = Bundle(url: appURL) {
            if let displayName = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, !displayName.isEmpty {
                return displayName
            }
            if let name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String, !name.isEmpty {
                return name
            }
            return appURL.deletingPathExtension().lastPathComponent
        }
        // 常见默认忽略应用的中文友好名称兜底
        switch bundleID.lowercased() {
        case "com.1password.1password": return "1Password"
        case "com.agilebits.onepassword7": return "1Password 7"
        case "com.bitwarden.desktop": return "Bitwarden"
        case "com.apple.keychainaccess": return "钥匙串访问"
        default: return bundleID
        }
    }

    // MARK: - 存储统计与维护

    func refreshStats() {
        isLoadingStats = true
        Task { [weak self] in
            guard let self else { return }
            do {
                let loaded = try await self.storage.fetchStorageStats()
                self.stats = loaded
            } catch {
                self.storageOperationFeedback = "读取存储统计失败：\(error.localizedDescription)"
            }
            self.isLoadingStats = false
        }
    }

    func openDataDirectoryInFinder() {
        NSWorkspace.shared.open(dataDirectoryURL)
    }

    private func persistRetentionPolicyIfReady() {
        guard isInitialized else { return }
        let policy = RetentionPolicy(
            maxAgeDays: maxAgeEnabled ? max(1, maxAgeDays) : nil,
            maxItemCount: maxCountEnabled ? max(100, maxItemCount) : nil
        )
        retentionPolicyStore.update(policy)
    }

    func runRetentionCleanupNow() {
        let policy = retentionPolicyStore.policy
        guard policy.isEnabled else {
            storageOperationFeedback = "当前未启用任何清理策略。"
            return
        }

        isWorkingOnStorage = true
        storageOperationFeedback = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let deleted = try await self.storage.applyRetentionPolicy(policy)
                self.storageOperationFeedback = deleted > 0
                    ? "清理完成，已移除 \(deleted.formatted()) 条非置顶记录。"
                    : "没有符合清理条件的非置顶记录。"
                self.refreshStats()
            } catch {
                self.storageOperationFeedback = "执行清理失败：\(error.localizedDescription)"
            }
            self.isWorkingOnStorage = false
        }
    }

    func exportJSONWithSavePanel() {
        let panel = NSSavePanel()
        panel.title = "导出 HopClip 剪贴板历史（JSON）"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        panel.nameFieldStringValue = "HopClip-Export-\(formatter.string(from: Date())).json"

        guard panel.runModal() == .OK, let targetURL = panel.url else { return }

        isWorkingOnStorage = true
        storageOperationFeedback = "正在流式导出 JSON…"
        Task { [weak self] in
            guard let self else { return }
            do {
                let exportedCount = try await self.storage.exportJSON(to: targetURL)
                self.storageOperationFeedback = "已导出 \(exportedCount.formatted()) 条记录至 \(targetURL.lastPathComponent)"
            } catch {
                self.storageOperationFeedback = "导出失败：\(error.localizedDescription)"
            }
            self.isWorkingOnStorage = false
        }
    }

    func clearHistory(includePinned: Bool) {
        isWorkingOnStorage = true
        storageOperationFeedback = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let deleted = try await self.storage.clearAll(includePinned: includePinned)
                self.storageOperationFeedback = includePinned
                    ? "已清空全部历史（共删除 \(deleted.formatted()) 条，含置顶项）。"
                    : "已清空普通历史（共删除 \(deleted.formatted()) 条，已保留置顶项）。"
                self.refreshStats()
            } catch {
                self.storageOperationFeedback = "清空历史失败：\(error.localizedDescription)"
            }
            self.isWorkingOnStorage = false
        }
    }
}
