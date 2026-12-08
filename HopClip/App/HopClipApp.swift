// HopClipApp.swift
// HopClip 菜单栏应用入口（接入 MacAppShell：防双开、GitHub Releases 更新、关于窗口、开机自启与诊断反馈）

import AppKit
import HopClipCore
import MacAppShell
import MacAppShellCore
import SwiftUI

@main
struct HopClipApp: App {
    @NSApplicationDelegateAdaptor(HopClipAppDelegate.self) private var appDelegate
    @ObservedObject private var appState = AppRuntimeState.shared

    var body: some Scene {
        MenuBarExtra {
            if let errorMessage = appState.initializationError {
                Text("存储初始化失败：\(errorMessage)")
                    .foregroundStyle(.secondary)
            } else {
                Button("打开剪贴板历史") {
                    DispatchQueue.main.async {
                        appState.showPanel()
                    }
                }

                Divider()

                Button(appState.isPaused ? "恢复记录" : "暂停记录") {
                    appState.togglePause()
                }

                if !appState.isAccessibilityTrusted {
                    Button("授予辅助功能权限…") {
                        DispatchQueue.main.async {
                            appState.showAccessibilityGuide()
                        }
                    }
                }

                Button("设置…") {
                    DispatchQueue.main.async {
                        appState.showSettings()
                    }
                }
                .keyboardShortcut(",")

                Divider()

                Button("检查更新…") {
                    DispatchQueue.main.async {
                        appState.checkForUpdates()
                    }
                }

                Button("关于 \(AppShellConfig.metadata.appName)") {
                    DispatchQueue.main.async {
                        appState.showAboutWindow()
                    }
                }

                Button("反馈问题…") {
                    DispatchQueue.main.async {
                        appState.openFeedbackIssue()
                    }
                }

                if let lastError = appState.lastMonitorError {
                    Divider()
                    Text("最近错误：\(lastError)")
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            Button("退出 \(AppShellConfig.metadata.appName)") {
                appState.stop()
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        } label: {
            if appState.isPaused {
                Image(nsImage: MenuBarIconFactory.pausedClipboardIcon)
                    .accessibilityLabel("HopClip（已暂停）")
            } else {
                Image(systemName: "doc.on.clipboard")
                    .accessibilityLabel("HopClip")
            }
        }
    }
}

/// 负责在应用启动最早期执行防双开检测、静默开机判定以及唤醒监听
@MainActor
final class HopClipAppDelegate: NSObject, NSApplicationDelegate {
    private let singleInstanceGuard = SingleInstanceGuard()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let allowMultiple: Bool
        #if DEBUG
        allowMultiple = CommandLine.arguments.contains("--allow-multiple")
        #else
        allowMultiple = false
        #endif

        // 1. 防双开：若已有实例运行，通知旧实例唤起后立即退出，避免重复打开数据库与冲突快捷键
        if !allowMultiple, singleInstanceGuard.terminateIfDuplicate() {
            return
        }

        // 2. 检测是否为开机自启静默拉起（若是则跳过首次权限引导弹窗，避免打断登录流程）
        let launchedAsLoginItem = LaunchAtLoginController.isLaunchedAsLoginItem()

        // 3. 初始化应用核心运行时与 MacAppShell 更新/关于模块
        let runtime = AppRuntimeState.shared
        runtime.bootstrap(
            launchedAsLoginItem: launchedAsLoginItem,
            singleInstanceGuard: singleInstanceGuard
        )

        // 4. 监听后续重复启动发来的唤醒请求（菜单栏应用直接唤出历史面板）
        singleInstanceGuard.observeActivationRequests { [weak runtime] in
            runtime?.showPanel()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        singleInstanceGuard.stopObserving()
        AppRuntimeState.shared.stop()
    }
}

/// 负责应用启动时组装核心层、历史面板、权限引导窗、设置窗口以及 MacAppShell 基础设施
@MainActor
final class AppRuntimeState: ObservableObject {
    static let shared = AppRuntimeState()

    private static let hasShownAccessibilityGuideKey = "com.hopclip.hasShownAccessibilityGuide"

    @Published private(set) var initializationError: String?
    @Published private(set) var lastMonitorError: String?
    @Published private(set) var isPaused: Bool = false
    @Published private(set) var isAccessibilityTrusted: Bool = false

    private(set) var databaseManager: DatabaseManager?
    private(set) var clipStorage: SQLiteClipStorage?
    private(set) var searchService: SQLiteSearchService?
    private(set) var ignoredAppsStore: IgnoredAppsStore?
    private(set) var retentionPolicyStore: RetentionPolicyStore?
    private(set) var clipboardMonitor: ClipboardMonitor?
    private(set) var pasteService: PasteService?
    private(set) var panelController: PanelController?

    let launchAtLoginController = LaunchAtLoginController()
    let updater = GitHubUpdateChecker(metadata: AppShellConfig.metadata)

    private let accessibilityChecker = AccessibilityChecker()
    private var accessibilityGuideController: AccessibilityGuideWindowController?
    private var settingsWindowController: SettingsWindowController?
    private var aboutWindowController: AboutWindowController?
    private var retentionTimer: Timer?
    private var dataDirectoryURL: URL?
    private var lastKnownClipCount: Int?
    private var isBootstrapped = false

    private init() {
        self.isAccessibilityTrusted = accessibilityChecker.isTrusted
    }

    func bootstrap(
        launchedAsLoginItem: Bool,
        singleInstanceGuard: SingleInstanceGuard
    ) {
        guard !isBootstrapped else { return }
        isBootstrapped = true

        // 关键联动：在线更新重启前停止防双开监听并有序收尾，防止新版本被误拦截
        updater.onBeforeTerminate = { [weak self, weak singleInstanceGuard] in
            singleInstanceGuard?.stopObserving()
            self?.stop()
        }

        do {
            let paths = try StoragePaths.defaultPaths()
            let dbManager = try DatabaseManager(databaseURL: paths.databaseURL)
            let blobStore = try BlobStore(
                blobsDirectoryURL: paths.blobsDirectoryURL,
                thumbnailsDirectoryURL: paths.thumbnailsDirectoryURL
            )
            let storage = SQLiteClipStorage(databaseManager: dbManager, blobStore: blobStore)
            let search = SQLiteSearchService(databaseManager: dbManager)
            let ignoredApps = IgnoredAppsStore()
            let retentionStore = RetentionPolicyStore()

            let monitor = ClipboardMonitor(
                storage: storage,
                pasteboard: SystemPasteboardReader(),
                appProvider: SystemFrontmostApplicationProvider(),
                ignoredApps: ignoredApps,
                onSaved: { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.refreshClipCountSnapshot()
                    }
                },
                onError: { [weak self] error in
                    Task { @MainActor [weak self] in
                        self?.lastMonitorError = error.localizedDescription
                    }
                }
            )

            let writer = ClipboardWriter(storage: storage, monitor: monitor)
            let paste = PasteService(
                clipboardWriter: writer,
                accessibilityChecker: accessibilityChecker,
                keySynthesizer: CGEventKeySynthesizer()
            )
            let thumbnailCache = ThumbnailImageCache(blobStore: blobStore)
            let viewModel = PanelViewModel(
                storage: storage,
                searchService: search,
                pasteService: paste,
                thumbnailCache: thumbnailCache
            )
            let controller = PanelController(viewModel: viewModel)

            self.dataDirectoryURL = paths.rootDirectoryURL
            self.databaseManager = dbManager
            self.clipStorage = storage
            self.searchService = search
            self.ignoredAppsStore = ignoredApps
            self.retentionPolicyStore = retentionStore
            self.clipboardMonitor = monitor
            self.pasteService = paste
            self.panelController = controller

            monitor.start()
            refreshClipCountSnapshot()
            scheduleRetentionCleanup()
            updater.startScheduledChecks()

            if !launchedAsLoginItem {
                checkAccessibilityOnFirstLaunch()
            }
        } catch {
            self.initializationError = error.localizedDescription
        }
    }

    // MARK: - 面板、设置、关于、更新与反馈入口

    func showPanel() {
        refreshAccessibilityStatus()
        panelController?.show()
    }

    func showSettings() {
        guard let storage = clipStorage,
              let ignoredApps = ignoredAppsStore,
              let retentionStore = retentionPolicyStore,
              let dataDir = dataDirectoryURL else {
            return
        }

        if settingsWindowController == nil {
            let vm = SettingsViewModel(
                storage: storage,
                ignoredAppsStore: ignoredApps,
                retentionPolicyStore: retentionStore,
                accessibilityChecker: accessibilityChecker,
                launchAtLoginController: launchAtLoginController,
                updater: updater,
                dataDirectoryURL: dataDir,
                extraDiagnostics: { [weak self] in
                    self?.makeDiagnosticFields() ?? []
                },
                onAccessibilityTrustChanged: { [weak self] trusted in
                    self?.isAccessibilityTrusted = trusted
                }
            )
            settingsWindowController = SettingsWindowController(viewModel: vm)
        }
        settingsWindowController?.show()
    }

    func showAboutWindow() {
        if aboutWindowController == nil {
            aboutWindowController = AboutWindowController(
                metadata: AppShellConfig.metadata,
                extraDiagnostics: { [weak self] in
                    self?.makeDiagnosticFields() ?? []
                },
                onCheckForUpdates: { [weak self] in
                    self?.checkForUpdates()
                }
            )
        }
        aboutWindowController?.showWindow()
    }

    func checkForUpdates() {
        Task {
            await updater.check(userInitiated: true, presentAlert: true)
        }
    }

    func openFeedbackIssue() {
        DiagnosticsReporter.openGitHubIssue(
            metadata: AppShellConfig.metadata,
            extraFields: makeDiagnosticFields()
        )
    }

    func showAccessibilityGuide() {
        if accessibilityGuideController == nil {
            accessibilityGuideController = AccessibilityGuideWindowController(
                accessibilityChecker: accessibilityChecker,
                onTrustChanged: { [weak self] trusted in
                    self?.isAccessibilityTrusted = trusted
                }
            )
        }
        accessibilityGuideController?.show()
    }

    func refreshAccessibilityStatus() {
        isAccessibilityTrusted = accessibilityChecker.isTrusted
    }

    func togglePause() {
        guard let monitor = clipboardMonitor else { return }
        let nextPaused = !isPaused
        monitor.setPaused(nextPaused)
        isPaused = nextPaused
    }

    func stop() {
        updater.stopScheduledChecks()
        retentionTimer?.invalidate()
        retentionTimer = nil
        settingsWindowController?.close()
        accessibilityGuideController?.close()
        panelController?.hide()
        clipboardMonitor?.stop()
    }

    // MARK: - 诊断信息（严格脱敏，不包含任何剪贴板历史内容或敏感路径）

    func makeDiagnosticFields() -> [DiagnosticsField] {
        var fields: [DiagnosticsField] = [
            DiagnosticsField(
                label: "Accessibility",
                value: accessibilityChecker.isTrusted ? "Granted" : "Not Granted"
            ),
            DiagnosticsField(
                label: "Clipboard Monitor",
                value: isPaused ? "Paused" : "Active"
            ),
            DiagnosticsField(
                label: "Ignored Apps Count",
                value: "\(ignoredAppsStore?.bundleIDs.count ?? 0)"
            )
        ]

        if let policy = retentionPolicyStore?.policy {
            let policyDesc: String
            if !policy.isEnabled {
                policyDesc = "Disabled (Permanent)"
            } else {
                var parts: [String] = []
                if let days = policy.maxAgeDays { parts.append("maxAge=\(days)d") }
                if let maxCount = policy.maxItemCount { parts.append("maxItems=\(maxCount)") }
                policyDesc = parts.joined(separator: ", ")
            }
            fields.append(DiagnosticsField(label: "Retention Policy", value: policyDesc))
        }

        if let count = lastKnownClipCount {
            fields.append(DiagnosticsField(label: "Stored Clips", value: "\(count)"))
        }

        return fields
    }

    // MARK: - 内部维护任务

    private func refreshClipCountSnapshot() {
        guard let storage = clipStorage else { return }
        Task { [weak self] in
            if let count = try? await storage.totalCount() {
                self?.lastKnownClipCount = count
            }
        }
    }

    private func scheduleRetentionCleanup() {
        runRetentionCleanupIfEnabled()

        let timer = Timer(timeInterval: 3_600, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.runRetentionCleanupIfEnabled()
            }
        }
        timer.tolerance = 300
        RunLoop.main.add(timer, forMode: .common)
        self.retentionTimer = timer
    }

    private func runRetentionCleanupIfEnabled() {
        guard let storage = clipStorage,
              let policy = retentionPolicyStore?.policy,
              policy.isEnabled else {
            return
        }
        Task.detached(priority: .utility) {
            _ = try? await storage.applyRetentionPolicy(policy)
        }
    }

    private func checkAccessibilityOnFirstLaunch() {
        let trusted = accessibilityChecker.isTrusted
        isAccessibilityTrusted = trusted
        guard !trusted else { return }

        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: Self.hasShownAccessibilityGuideKey) {
            defaults.set(true, forKey: Self.hasShownAccessibilityGuideKey)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, !self.accessibilityChecker.isTrusted else { return }
                self.showAccessibilityGuide()
            }
        }
    }
}

/// 生成菜单栏暂停态使用的带斜线模板图标（SF Symbols 未内置 doc.on.clipboard.slash）
private enum MenuBarIconFactory {
    static let pausedClipboardIcon: NSImage = {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .regular)
            if let baseSymbol = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let symbolSize = baseSymbol.size
                let drawRect = NSRect(
                    x: (rect.width - symbolSize.width) / 2,
                    y: (rect.height - symbolSize.height) / 2,
                    width: symbolSize.width,
                    height: symbolSize.height
                )
                baseSymbol.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 0.65)
            }

            let start = NSPoint(x: 3.0, y: 15.0)
            let end = NSPoint(x: 15.0, y: 3.0)

            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.compositingOperation = .clear
            let cutout = NSBezierPath()
            cutout.lineWidth = 3.2
            cutout.lineCapStyle = .round
            cutout.move(to: start)
            cutout.line(to: end)
            cutout.stroke()
            NSGraphicsContext.restoreGraphicsState()

            NSColor.black.setStroke()
            let slash = NSBezierPath()
            slash.lineWidth = 1.5
            slash.lineCapStyle = .round
            slash.move(to: start)
            slash.line(to: end)
            slash.stroke()

            return true
        }
        image.isTemplate = true
        return image
    }()
}
