// SettingsViewModel.swift
// 设置窗口状态管理：开机自启（MacAppShell LaunchAtLoginController）、忽略应用列表、存储统计、可选清理策略、流式 JSON 导出、清空历史与更新/诊断桥接

import AppKit
import Foundation
import HopClipCore
import MacAppShell
import MacAppShellCore
import UniformTypeIdentifiers

/// 设置窗口共享视图模型
@MainActor
final class SettingsViewModel: ObservableObject {
    // MARK: - 依赖

    private let storage: any ClipStorageProtocol
    private let ignoredAppsStore: IgnoredAppsStore
    private let retentionPolicyStore: RetentionPolicyStore
    private let ocrSettingsStore: OCRSettingsStore
    private let accessibilityChecker: any AccessibilityChecking
    private let dataDirectoryURL: URL
    private let onAccessibilityTrustChanged: (Bool) -> Void
    private let onOCREnabledChanged: (Bool) -> Void
    private let onPositionModeChanged: (PanelPositionMode) -> Void
    private let onAppearanceModeChanged: (PanelAppearanceMode) -> Void
    private let onTagsChanged: () -> Void

    let launchAtLoginController: LaunchAtLoginController
    let updater: GitHubUpdateChecker
    let extraDiagnostics: () -> [DiagnosticsField]

    // MARK: - 通用（权限、弹窗定位、面板外观、离线 OCR）

    @Published private(set) var isAccessibilityTrusted: Bool = false
    @Published var panelPositionMode: PanelPositionMode = PanelPositionStore.shared.mode {
        didSet {
            guard isInitialized, oldValue != panelPositionMode else { return }
            PanelPositionStore.shared.mode = panelPositionMode
            onPositionModeChanged(panelPositionMode)
        }
    }
    @Published var panelAppearanceMode: PanelAppearanceMode = PanelPositionStore.shared.appearanceMode {
        didSet {
            guard isInitialized, oldValue != panelAppearanceMode else { return }
            PanelPositionStore.shared.appearanceMode = panelAppearanceMode
            onAppearanceModeChanged(panelAppearanceMode)
        }
    }
    @Published var isOfflineOCREnabled: Bool = true {
        didSet {
            guard isInitialized, oldValue != isOfflineOCREnabled else { return }
            ocrSettingsStore.isEnabled = isOfflineOCREnabled
            onOCREnabledChanged(isOfflineOCREnabled)
        }
    }

    // MARK: - 隐私（忽略应用列表）

    @Published private(set) var ignoredBundleIDs: [String] = []
    @Published var manualBundleIDInput: String = ""

    // MARK: - 标签管理（v0.3.0）

    @Published private(set) var tags: [ClipTag] = []
    @Published var newTagNameInput: String = ""
    @Published var newTagColorHex: String = ClipTag.presetColors[0]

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
        ocrSettingsStore: OCRSettingsStore,
        accessibilityChecker: any AccessibilityChecking,
        launchAtLoginController: LaunchAtLoginController,
        updater: GitHubUpdateChecker,
        dataDirectoryURL: URL,
        extraDiagnostics: @escaping () -> [DiagnosticsField],
        onAccessibilityTrustChanged: @escaping (Bool) -> Void,
        onOCREnabledChanged: @escaping (Bool) -> Void = { _ in },
        onPositionModeChanged: @escaping (PanelPositionMode) -> Void = { _ in },
        onAppearanceModeChanged: @escaping (PanelAppearanceMode) -> Void = { _ in },
        onTagsChanged: @escaping () -> Void = {}
    ) {
        self.storage = storage
        self.ignoredAppsStore = ignoredAppsStore
        self.retentionPolicyStore = retentionPolicyStore
        self.ocrSettingsStore = ocrSettingsStore
        self.accessibilityChecker = accessibilityChecker
        self.launchAtLoginController = launchAtLoginController
        self.updater = updater
        self.dataDirectoryURL = dataDirectoryURL
        self.extraDiagnostics = extraDiagnostics
        self.onAccessibilityTrustChanged = onAccessibilityTrustChanged
        self.onOCREnabledChanged = onOCREnabledChanged
        self.onPositionModeChanged = onPositionModeChanged
        self.onAppearanceModeChanged = onAppearanceModeChanged
        self.onTagsChanged = onTagsChanged

        self.panelPositionMode = PanelPositionStore.shared.mode
        self.panelAppearanceMode = PanelPositionStore.shared.appearanceMode
        self.isOfflineOCREnabled = ocrSettingsStore.isEnabled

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
        launchAtLoginController.refresh()
        refreshAccessibilityStatus()
        panelPositionMode = PanelPositionStore.shared.mode
        panelAppearanceMode = PanelPositionStore.shared.appearanceMode
        isOfflineOCREnabled = ocrSettingsStore.isEnabled
        ignoredBundleIDs = ignoredAppsStore.bundleIDs
        refreshTags()
        refreshStats()
    }

    // MARK: - 标签管理（v0.3.0）

    func refreshTags() {
        Task { [weak self] in
            guard let self else { return }
            if let fetched = try? await self.storage.fetchAllTags() {
                self.tags = fetched
            }
        }
    }

    func createTagFromSettings() {
        let trimmed = newTagNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let color = newTagColorHex
        newTagNameInput = ""

        Task { [weak self] in
            guard let self else { return }
            if (try? await self.storage.createTag(name: trimmed, colorHex: color)) != nil {
                self.refreshTags()
                self.onTagsChanged()
            }
        }
    }

    func updateTagColor(_ tag: ClipTag, colorHex: String) {
        Task { [weak self] in
            guard let self else { return }
            if (try? await self.storage.updateTag(id: tag.id, name: tag.name, colorHex: colorHex)) != nil {
                self.refreshTags()
                self.onTagsChanged()
            }
        }
    }

    func renameTag(_ tag: ClipTag, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != tag.name else { return }
        Task { [weak self] in
            guard let self else { return }
            if (try? await self.storage.updateTag(id: tag.id, name: trimmed, colorHex: tag.colorHex)) != nil {
                self.refreshTags()
                self.onTagsChanged()
            }
        }
    }

    func deleteTag(_ tag: ClipTag) {
        Task { [weak self] in
            guard let self else { return }
            if (try? await self.storage.deleteTag(id: tag.id)) == true {
                self.refreshTags()
                self.onTagsChanged()
            }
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
